import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import '../../core/api.dart' show ApiError;
import 'reference_picker.dart';
import 'canvas_ports.dart';
import 'study_document.dart';

final _updates = Expando<ValueNotifier<int>>();
ValueNotifier<int> portalChanges(CanvasScope scope) => _updates[scope] ??= ValueNotifier(0);

StudyCard insertPortal(CanvasScope scope, CanvasRef ref, {Offset? at, StudyCard? beside}) {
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
    _delay = Timer(Motion.short4, _refresh);
  }

  Future<Map> _resolve() async {
    final scope = widget.scope;
    final seen = {widget.card.id};
    var link = widget.card.portal;
    // Follow local chains from the live document, including unsaved changes.
    while (true) {
      final ref = CoursiveRef.parse(link);
      if (ref is! CanvasRef || ref.ink) return const {};
      if (ref.canvasId != scope.widget.canvasId) {
        return scope.widget.api.previewPortal(scope.widget.canvasId, link);
      }
      if (!seen.add(ref.cardId) || seen.length > 16) return const {'cycle': true};
      final card = document.cardById(ref.cardId);
      if (card == null) return const {};
      if (card.portal.isEmpty) {
        return {
          'link': link,
          'canvas': scope.widget.title ?? l10n.canvasDefaultTitle,
          'title': scope.scene.cardHeader(card),
          'summary': card.contentText.characters.take(180).toString(),
        };
      }
      link = card.portal;
    }
  }

  Future<void> _refresh() async {
    final ticket = ++version;
    final link = widget.card.portal;
    Map result;
    try {
      result = await _resolve();
    } catch (error) {
      result = error is ApiError && error.status == 404 ? const {} : const {'retry': true};
    }
    if (!mounted || ticket != version || widget.card.portal != link) return;
    setState(() => preview = result);
  }

  Future<void> _rebind() async {
    final scope = widget.scope;
    final card = widget.card;
    final original = card.portal;
    final link = await pickReference(
      context,
      scope.widget.api,
      canvas: scope.widget.canvasId,
      doc: document,
      draggable: false,
      canvasOnly: true,
    );
    if (link == null ||
        !mounted ||
        !scope.mounted ||
        scope.document != document ||
        document.cardById(card.id) != card ||
        !document.editable(card.layer) ||
        card.portal != original) {
      return;
    }
    final ref = CoursiveRef.parse(link.url);
    if (ref is! CanvasRef ||
        ref.ink ||
        ref.cardId.isEmpty ||
        (ref.canvasId == scope.widget.canvasId && ref.cardId == card.id)) {
      scope.toast(l10n.canvasPortalInvalid);
      return;
    }
    final next = ref.link.toString();
    if (next == original) return;
    document.checkpoint();
    card
      ..portal = next
      ..text = next
      ..title = link.label;
    document.changed();
    _delay?.cancel();
    setState(() => preview = null);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final p = preview;
    final ref = CoursiveRef.parse(p?['link'] as String? ?? '');
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final cycle = p?['cycle'] == true;
    final retry = p?['retry'] == true;
    final warning = p != null && ref == null;
    final badge = FabricBadge(
      ref != null
          ? Icons.open_in_new_rounded
          : cycle
          ? Icons.loop
          : warning
          ? Icons.link_off
          : Icons.link,
      warning ? cs.errorContainer : cs.primaryContainer,
      warning ? cs.onErrorContainer : cs.onPrimaryContainer,
    );
    return Material(
      type: MaterialType.transparency,
      child: Ink(
        decoration: ShapeDecoration(
          color: fabricSurface(context).color,
          shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.lg)),
        ),
        child: InkWell(
          customBorder: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.lg)),
          onTap: ref == null ? null : () => widget.scope.reader.openMarkdownReference(ref),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
            child: Row(
              children: [
                badge,
                const SizedBox(width: Space.md),
                Expanded(
                  child: ref == null
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Flexible(
                              child: Text(
                                p == null
                                    ? l10n.canvasPortalLoading
                                    : cycle
                                    ? l10n.canvasCycle
                                    : retry
                                    ? l10n.commonConnectionFailed
                                    : l10n.canvasInvalidPortal,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            if (p == null) ...[
                              const SizedBox(height: Space.sm),
                              const LinearProgressIndicator(),
                            ] else
                              TextButton.icon(
                                onPressed: retry
                                    ? _refresh
                                    : document.editable(widget.card.layer)
                                    ? _rebind
                                    : null,
                                icon: Icon(retry ? Icons.refresh : Icons.edit_outlined, size: 16),
                                label: Text(retry ? l10n.commonRetry : l10n.mdTarget),
                              ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              p?['canvas'] as String? ?? l10n.canvasDefaultTitle,
                              style: theme.textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              p?['title'] as String? ?? widget.card.title,
                              style: theme.textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Flexible(
                              child: Text(
                                p?['summary'] as String? ?? '',
                                style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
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
      ),
    );
  }
}
