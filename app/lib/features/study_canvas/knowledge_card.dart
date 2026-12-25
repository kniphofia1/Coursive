import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../widgets/coursive_markdown.dart';
import '../practice/quiz.dart';
import '../practice/quiz_models.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart' hide DrawerController;
import 'package:val_latex_flutter/val_latex_flutter.dart' hide Segment;

import 'study_document.dart';
import 'study_theme.dart';

double selectionRasterRatio(Size viewport) =>
    math.min(4.0, math.sqrt(12000000 / math.max(1, viewport.width * viewport.height)));

Rect normalizeRegion(Rect r, Rect parent) => Rect.fromLTWH(
  ((r.left - parent.left) / parent.width).clamp(0, 1),
  ((r.top - parent.top) / parent.height).clamp(0, 1),
  (r.width / parent.width).clamp(.000001, 1),
  (r.height / parent.height).clamp(.000001, 1),
);

Rect sourceBounds(StudyCard card) {
  if (card.type != 'pdfdoc') return card.rect;
  final area = Rect.fromLTWH(
    card.rect.left,
    card.rect.top + 36,
    card.rect.width,
    math.max(1, card.rect.height - 72),
  );
  var width = area.width, height = width / card.pageAspect;
  if (height > area.height) {
    height = area.height;
    width = height * card.pageAspect;
  }
  return Rect.fromCenter(center: area.center, width: width, height: height);
}

class CanvasKnowledgeBody extends StatelessWidget {
  const CanvasKnowledgeBody({
    super.key,
    required this.card,
    required this.onSource,
    required this.onBeginAnswer,
    required this.onAnswer,
    required this.editable,
    this.onExercise,
    this.markdown,
    this.navigation,
  });
  final ValueListenable<Map?>? navigation;
  final StudyCard card;
  final ValueChanged<StudyAnchor> onSource;
  final VoidCallback onBeginAnswer;
  final void Function(int, String) onAnswer;
  final bool editable;
  final void Function(int index, bool review)? onExercise;
  final Widget Function(int index, String body)? markdown;
  Widget _quiz(int? focusItem) => QuizCard(
    key: ValueKey('native-quiz/${card.documentId}'),
    quiz: Quiz({'id': card.documentId, 'title': card.title, 'count': card.blocks.length}),
    live: true,
    focusItem: focusItem,
  );

  List<Widget> _lessonBlocks(BuildContext context, int start) {
    final widgets = <Widget>[];
    for (var i = start; i < card.blocks.length; i++) {
      widgets.add(_block(context, i));
      if (onExercise != null && card.blocks[i].type == 'exercise' && i < card.blocks.length - 1) {
        widgets.add(
          ExpansionTile(
            key: PageStorageKey('study-reader/${card.id}/continue/$i'),
            title: Text(l10n.studyHandoutContinue),
            children: _lessonBlocks(context, i + 1),
          ),
        );
        break;
      }
    }
    return widgets;
  }

  Widget _block(BuildContext context, int index) {
    final b = card.blocks[index];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: switch (b.type) {
        'heading' => SelectableText(
          b.text,
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: StudyChrome.of(context).ink),
        ),
        'list' || 'steps' => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < b.items.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: SelectableText('${b.type == 'steps' ? '${i + 1}.' : '•'} ${b.items[i]}'),
              ),
          ],
        ),
        'table' => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            columns: [for (final c in b.columns) DataColumn(label: Text(c))],
            rows: [
              for (final r in b.rows) DataRow(cells: [for (final v in r) DataCell(SelectableText(v))]),
            ],
          ),
        ),
        'code' => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          color: StudyChrome.of(context).surfaceSoft,
          child: SelectableText(
            '${b.language}\n${b.text}',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
        ),
        'math' => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Math.tex(b.text, onError: (_, _) => SelectableText(b.text)),
        ),
        'exercise' => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(b.text, style: const TextStyle(fontWeight: FontWeight.w600)),
            _StudyAnswer(
              key: ValueKey('${card.id}/answer/$index'),
              value: card.responses['$index'] ?? '',
              enabled: editable,
              onBegin: onBeginAnswer,
              onChanged: (v) => onAnswer(index, v),
            ),
            if (onExercise case final action?)
              Wrap(
                children: [
                  TextButton(
                    onPressed: editable ? () => action(index, false) : null,
                    child: Text(l10n.studyHandoutAside),
                  ),
                  TextButton(
                    onPressed: editable && (card.responses['$index']?.trim().isNotEmpty ?? false)
                        ? () => action(index, true)
                        : null,
                    child: Text(l10n.studyHandoutReview),
                  ),
                ],
              ),
            if (b.hint.isNotEmpty)
              ExpansionTile(
                title: const Text('提示'),
                children: [Padding(padding: const EdgeInsets.all(8), child: SelectableText(b.hint))],
              ),
            if (b.answer.isNotEmpty)
              ExpansionTile(
                title: const Text('答案与解析'),
                children: [Padding(padding: const EdgeInsets.all(8), child: SelectableText(b.answer))],
              ),
          ],
        ),
        _ => markdown?.call(index, b.text) ?? CoursiveMarkdown(b.text, allowRemoteImages: false),
      },
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: SingleChildScrollView(
      key: PageStorageKey("study-reader/${card.id}"),
      primary: false,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (card.type == 'practice' && card.generation == 'desk-quiz' && card.documentId.isNotEmpty)
            Semantics(
              label: l10n.deskActualQuiz,
              child: navigation == null ? _quiz(null) : ValueListenableBuilder<Map?>(
                valueListenable: navigation!,
                builder: (_, event, _) {
                  final item = event?['item_index'];
                  return _quiz(event?['anchor']?['objectId'] == card.id && item is int &&
                      item >= 0 && item < card.blocks.length ? item : null);
                },
              ),
            )
          else
            ..._lessonBlocks(context, 0),
          if (card.sources.isNotEmpty) ...[
            const Divider(),
            Text('引用来源', style: Theme.of(context).textTheme.labelMedium),
          ],
          for (final a in card.sources)
            TextButton.icon(
              style: TextButton.styleFrom(alignment: Alignment.centerLeft),
              onPressed: () => onSource(a),
              icon: const Icon(Icons.link, size: 15),
              label: Text(
                a.kind == 'video'
                    ? '视频 · ${fmtClock(a.timeStartMs)}–${fmtClock(a.timeEndMs)}'
                    : a.kind == 'ink'
                    ? '手写选区 · ${a.strokeIds.length} 段'
                    : '${a.kind.toUpperCase()}${a.page > 0 ? ' · 第 ${a.page} 页' : ''} · ${a.quote.substring(0, math.min(50, a.quote.length))}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    ),
  );
}

class _StudyAnswer extends StatefulWidget {
  const _StudyAnswer({
    super.key,
    required this.value,
    required this.enabled,
    required this.onBegin,
    required this.onChanged,
  });
  final String value;
  final bool enabled;
  final VoidCallback onBegin;
  final ValueChanged<String> onChanged;
  @override
  State<_StudyAnswer> createState() => _StudyAnswerState();
}

class _StudyAnswerState extends State<_StudyAnswer> {
  late final controller = TextEditingController(text: widget.value);
  final focus = FocusNode();
  @override
  void initState() {
    super.initState();
    focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    if (focus.hasFocus) widget.onBegin();
  }

  @override
  void didUpdateWidget(_StudyAnswer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (controller.text != widget.value) {
      controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    focus.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focus,
    enabled: widget.enabled,
    minLines: 2,
    maxLines: 6,
    maxLength: 4000,
    decoration: const InputDecoration(labelText: '我的作答', helperText: '随工作区保存'),
    onChanged: widget.onChanged,
  );
}
