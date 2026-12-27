import 'canvas_config.dart';
import 'study_ui_fabric_bridge.dart';
import '../../widgets/ui_fabric/fabric_parser.dart';
import '../chat/chat_session_adapter.dart';
import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide DrawerController;

import 'study_document.dart';

mixin CanvasDrawerActions on DrawerBase {
  @override
  Future<bool> drawerSignal(
    String kind,
    String source, {
    String? session,
    String? card,
    String summary = '',
    String? scope,
    bool quiet = false,
  }) async {
    try {
      final result = await widget.api.canvasSignal(canvasScope.edits.canvasId, {
        'event_id': drawerHash('$kind/$source'),
        'kind': kind,
        'source_id': source,
        'summary': summary,
        'session_id': ?session,
        'card_id': ?card,
        'scope': ?scope,
      });
      if (mounted && kind == 'explicit_correction' && result['state'] == 'queued') {
        toast(l10n.drawerAccepted, kind: ToastKind.success);
      }
      return true;
    } catch (_) {
      if (mounted && !quiet) toast(l10n.drawerSignalFailed, kind: ToastKind.error);
      return false;
    }
  }

  @override
  Future<void> drawerCitation(Map evidence) async {
    final anchor = evidence['anchor'] as Map?;
    if (anchor != null &&
        anchor['kind'] == 'pdf' &&
        (anchor['objectId'] ?? '') == '' &&
        anchor['original_path'] is String) {
      try {
        final preview = await widget.api.get(
          '${widget.api.canvasPath(canvasScope.edits.canvasId)}/folder/page',
          {
            if (anchor['source_lecture_id'] is String) 'lecture_id': anchor['source_lecture_id'] as String,
            'path': anchor['original_path'] as String,
            'page': '${anchor['page']}',
            'fingerprint': anchor['fingerprint'] as String,
          },
        ) as Map;
        if (!context.mounted) return;
        await showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text("${anchor['original_path']} · P${anchor['page']}"),
            content: InteractiveViewer(child: Image.memory(base64Decode(preview['data'] as String))),
          ),
        );
      } on ApiError catch (error) {
        if (mounted) toast(error.status == 412 ? l10n.studyEvidenceStale : l10n.studyEvidenceMissing);
      }
      return;
    }
    if (anchor == null ||
        !('${evidence['source_id']}'.startsWith('file-')) ||
        (anchor['objectId'] ?? '') != '' ||
        (anchor['original_path'] ?? '') == '') {
      await canvasScope.evidence.followEvidence(evidence);
      return;
    }
    try {
      final path = anchor['original_path'] as String,
          start = anchor['start'] as int,
          end = anchor['end'] as int;
      final part = await widget.api.verifyMaterialPassage(
        canvasScope.edits.canvasId,
        path,
        offset: start,
        end: end,
        fingerprint: anchor['fingerprint'] as String,
      );
      if (!context.mounted) return;
      if (part['fingerprint'] != anchor['fingerprint'] || part['offset'] != start || part['end'] != end) {
        toast(l10n.studyEvidenceStale, kind: ToastKind.warning);
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(path),
          content: SingleChildScrollView(child: SelectableText('${part['text']}')),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonClose))],
        ),
      );
    } on ApiError catch (error) {
      if (mounted) {
        toast(switch (error.status) {
          404 => l10n.studyEvidenceMissing,
          412 => l10n.studyEvidenceStale,
          _ => l10n.chatReferenceFailed,
        }, kind: ToastKind.warning);
      }
    } catch (_) {
      if (mounted) toast(l10n.studyEvidenceMissing, kind: ToastKind.warning);
    }
  }

  @override
  Future<void> keepDrawerTurn(Map turn, String session) => _paste(turn, session);

  @override
  Future<void> keepDrawerBlock(Map turn, String session, FabricBlock block, Map<String, String> localState) async {
    if (block.fallback || block.kind == 'actions' || !block.closed || turn['state'] != 'done') return;
    if (!fabricBlocks(turn['answer'] as String).any((b) => b.source == block.source)) return;
    await _paste(turn, session, block: block, localState: localState);
  }

  Future<void> _paste(Map turn, String session, {FabricBlock? block, Map<String, String>? localState}) async {
    final d = document;
    if (d == null || !d.editable(d.activeLayer)) return;
    final id = turn['id'] as String, answer = turn['answer'] as String;
    final pinId = block == null ? id : '$id#${block.hash}';
    final name = block?.title.replaceAll(fabricMarkers, '').trim() ?? '';
    final title = String.fromCharCodes((name.isEmpty ? '${turn['question'] ?? ''}' : name)
        .replaceAll(RegExp(r'[\r\n]+'), ' ').runes.take(60));
    final text = studyCanvasAnswer(block == null ? answer : '# $title\n\n${block.source}');
    if (text.trim().isEmpty) return;
    final anchors = studyAnswerSources(turn, d.cards, widget.canvasId);
    final first = anchors.firstOrNull;
    final source = first == null
        ? null
        : first.kind == 'ink'
        ? d.linkedInkBounds(first.strokeIds, region: first.inkRegion) ?? first.region
        : d.cards.where((c) => c.id == first.objectId).firstOrNull?.visualBounds;
    final rect = placeNear(source, block == null ? const Size(400, 240) : const Size(460, 360));
    try {
      if (block == null && studyAnswerNeedsDraft(turn)) {
        final task = drawerHash('$session/$id');
        if (!await canvasScope.mount.flush() || !mounted || document != d) return;
        await canvasScope.desk.loadDeskDrafts();
        if (!mounted || document != d) return;
        if (!canvasScope.desk.deskDrafts.any((draft) => draft['id'] == task)) {
          final parts = text
              .split(RegExp(r'\n(?=#{1,2} )'))
              .where((s) => s.trim().isNotEmpty)
              .toList();
          if (parts.length > 80) {
            parts.replaceRange(79, parts.length, [parts.skip(79).join('\n')]);
          }
          var top = rect.top;
          final operations = <Map<String, Object>>[];
          for (final (index, body) in parts.indexed) {
            final long = body.runes.length > 300 || '\n'.allMatches(body).length >= 5;
            final height = long ? 850.0 : 260.0;
            operations.add({
              'op': 'add',
              'id': drawerHash('$task/$index'),
              'layer': d.activeLayer,
              'x': rect.left,
              'y': top,
              'height': height,
              'title': parts.length == 1
                  ? title
                  : body.split('\n').first.replaceFirst(RegExp(r'^#+\s*'), '').characters.take(80).toString(),
              'text': body,
            });
            top += height + 32;
          }
          await widget.api.post('${canvasScope.desk.deskPath}/drafts/$task', {
            'base': d.baseHash,
            'title': title,
            'operations': operations,
          });
          if (!mounted || document != d) return;
          await canvasScope.desk.loadDeskDrafts();
        }
        if (mounted && document == d) {
          update(() => canvasScope.desk.deskPreview = task);
          panelKey.currentState?.dismiss();
        }
        return;
      }
      var card = pinnedCard({...turn, 'id': pinId}, session, const []);
      if (card == null) {
        if (!d.canAddObjects()) {
          toast(l10n.studyCardLimit, kind: ToastKind.warning);
          return;
        }
        card = StudyCard(
          id: studyId(),
          type: 'text',
          layer: d.activeLayer,
          rect: rect,
          title: title,
          text: text,
          format: 'markdown',
          documentId: id,
          generation: studyPinGeneration(session, pinId),
          sources: anchors,
        );
        final core = panelKey.currentState?.core;
        migrateFabricState(card, core == null ? null : chatFabricState(core), '$session/$id', local: localState);
        d.checkpoint();
        d.cards.add(card);
        pendingDrawerPastes.add(card.id);
        d.changed();
      }
      canvasScope.evidence.centerInReadingArea(card.rect);
      if (!pendingDrawerPastes.remove(card.id)) {
        toast(l10n.drawerLocatedPaste);
        return;
      }
      toast(l10n.drawerPasted, kind: ToastKind.success);
      try {
        final saved = await canvasScope.mount.flush();
        if (!mounted || document != d) return;
        if (!saved || !await drawerSignal('answer_pasted', pinId, session: session, card: card.id)) {
          if (mounted && document == d) pendingDrawerPastes.add(card.id);
        }
      } catch (_) {
        if (!mounted || document != d) return;
        pendingDrawerPastes.add(card.id);
        rethrow;
      }
    } catch (error) {
      if (mounted) toast(errorText(error, fallback: l10n.studySaveFailed), kind: ToastKind.error);
    }
  }
}
