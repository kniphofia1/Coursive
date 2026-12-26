import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import 'canvas_ports.dart';
import 'study_document.dart';

final _updates = Expando<ValueNotifier<int>>();
ValueNotifier<int> portalChanges(CanvasScope scope) =>
    _updates[scope] ??= ValueNotifier(0);

StudyCard insertPortal(
  CanvasScope scope,
  CanvasRef ref, {
  Offset? at,
  StudyCard? beside,
}) {
  final d = scope.document!;
  if (!d.canAddObjects() || !d.editable(d.activeLayer)) {
    throw StateError(l10n.studyLayerUnavailable);
  }
  final uri = ref.link.toString();
  const size = Size(320, 142);
  final card = StudyCard(
    id: studyId(),
    type: 'text',
    layer: d.activeLayer,
    title: beside == null ? l10n.canvasJump : scope.scene.cardHeader(beside),
    text: uri,
    portal: uri,
    rect: at == null
        ? scope.drawer.placeNear(beside?.visualBounds, size)
        : Rect.fromCenter(center: at, width: size.width, height: size.height),
  );
  d.checkpoint();
  d.cards.add(card);
  d.changed();
  scope.viewport.centerCard(card);
  return card;
}

class PortalCard extends StatefulWidget {
  const PortalCard({super.key, required this.scope, required this.card});
  final CanvasScope scope;
  final StudyCard card;
  @override
  State<PortalCard> createState() => _PortalState();
}

class _PortalState extends State<PortalCard> {
  late final changes = portalChanges(widget.scope);
  late final document = widget.scope.document!;
  Timer? _delay;
  Map? preview;
  int version = 0;
  @override
  void initState() {
    super.initState();
    changes.addListener(_schedule);
    document.addListener(_schedule);
    _refresh();
  }

  @override
  void dispose() {
    _delay?.cancel();
    changes.removeListener(_schedule);
    document.removeListener(_schedule);
    super.dispose();
  }

  void _schedule() {
    _delay?.cancel();
    _delay = Timer(const Duration(milliseconds: 180), _refresh);
  }

  Future<void> _refresh() async {
    final ticket = ++version;
    final scope = widget.scope;
    Map result = {};
    try {
      final ref = CoursiveRef.parse(widget.card.portal);
      if (ref is CanvasRef && ref.canvasId == scope.widget.canvasId) {
        final card = document.cardById(ref.cardId);
        if (card != null && card.portal.isEmpty) {
          result = {
            'link': widget.card.portal,
            'canvas': scope.widget.title ?? scope.widget.canvasId,
            'title': scope.scene.cardHeader(card),
            'summary': card.contentText.characters.take(180).toString(),
          };
        } else if (card != null) {
          result = await scope.widget.api.previewPortal(
            scope.widget.canvasId,
            widget.card.portal,
          );
        }
      } else {
        result = await scope.widget.api.previewPortal(
          scope.widget.canvasId,
          widget.card.portal,
        );
      }
    } catch (_) {
      /* Missing and deleted sources render an inert reference. */
    }
    if (mounted && ticket == version) setState(() => preview = result);
  }

  @override
  Widget build(BuildContext context) {
    final p = preview;
    if (p == null) return const Center(child: Icon(Icons.link));
    final ref = CoursiveRef.parse(p['link'] as String? ?? '');
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.secondaryContainer.withValues(alpha: .38),
      child: InkWell(
        onTap: ref == null
            ? null
            : () => widget.scope.reader.openMarkdownReference(ref),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            children: [
              Icon(
                ref == null ? Icons.link_off : Icons.open_in_new,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ref == null
                    ? Text(
                        p['cycle'] == true
                            ? l10n.canvasCycle
                            : l10n.canvasInvalidPortal,
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '${p['canvas']}',
                            style: theme.textTheme.labelSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            '${p['title']}',
                            style: theme.textTheme.titleSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Flexible(
                            child: Text(
                              '${p['summary']}',
                              style: theme.textTheme.bodySmall,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
