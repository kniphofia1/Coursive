import 'dart:convert' show LineSplitter, utf8;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import 'study_content.dart';

/// Owns a private working copy supplied by the caller. Fields retain selection
/// across keyboard and window changes, and are disposed with the dialog.
class KnowledgeEditor extends StatefulWidget {
  const KnowledgeEditor({
    super.key,
    required this.title,
    required this.blocks,
    required this.ready,
  });

  final String title;
  final List<StudyBlock> blocks;
  final bool Function() ready;

  @override
  State<KnowledgeEditor> createState() => _KnowledgeEditorState();
}

class _KnowledgeEditorState extends State<KnowledgeEditor> {
  final _form = GlobalKey<FormState>();
  late String _title = widget.title;
  bool _edited = false;

  void _submit() {
    if (!_edited) {
      Navigator.pop(context);
      return;
    }
    final invalid = _form.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      final first = invalid.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (first.mounted) {
          Scrollable.ensureVisible(first.context, alignment: .3);
        }
      });
      return;
    }
    if (widget.ready()) Navigator.pop(context, _title);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.studyCardEditKnowledge),
    content: SizedBox(
      width: 650,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          onChanged: () => _edited = true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: widget.title,
                maxLength: 240,
                decoration: InputDecoration(labelText: l10n.commonTitle),
                onChanged: (value) => _title = value,
                validator: (_) => utf8.encode(_title).length > 960
                    ? l10n.studyCanvasLabelTooLong
                    : null,
              ),
              for (final block in widget.blocks) ...[
                const SizedBox(height: Space.md),
                _body(block),
                if (block.type == 'exercise') ...[
                  TextFormField(
                    initialValue: block.hint,
                    decoration: InputDecoration(labelText: l10n.practiceHint),
                    onChanged: (v) => block.hint = v,
                  ),
                  TextFormField(
                    initialValue: block.answer,
                    minLines: 2,
                    maxLines: 5,
                    decoration: InputDecoration(
                      labelText: l10n.studyKnowledgeAnswer,
                    ),
                    onChanged: (v) => block.answer = v,
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(l10n.commonCancel),
      ),
      FilledButton(onPressed: _submit, child: Text(l10n.commonSave)),
    ],
  );

  Widget _body(StudyBlock block) {
    final table = block.type == 'table';
    final list = block.type == 'list' || block.type == 'steps';
    final value = table
        ? [block.columns, ...block.rows].map((row) => row.join('\t')).join('\n')
        : list
        ? block.items.join('\n')
        : block.text;
    final label = switch (block.type) {
      'table' => l10n.studyKnowledgeTable,
      'heading' => l10n.studyKnowledgeHeading,
      'list' => l10n.studyKnowledgeList,
      'steps' => l10n.studyKnowledgeSteps,
      'code' => l10n.studyKnowledgeCode,
      'math' => l10n.studyKnowledgeMath,
      'exercise' => l10n.studyKnowledgeExercise,
      _ => l10n.studyKnowledgeParagraph,
    };
    return TextFormField(
      initialValue: value,
      minLines: 2,
      maxLines: 9,
      decoration: InputDecoration(labelText: label, errorMaxLines: 3),
      onChanged: (text) {
        if (table) {
          // Spreadsheet clipboards delimit records with LF or CRLF.
          // Keep a trailing tab (an empty cell) but ignore the record terminator.
          final rows = LineSplitter.split(text)
              .map((line) => line.split('\t'))
              .toList();
          block.columns = rows.firstOrNull ?? [''];
          block.rows = rows.skip(1).toList();
        } else if (list) {
          block.items = LineSplitter.split(text).toList();
        } else {
          block.text = text;
        }
      },
      validator: (_) => _issue(block),
    );
  }

  // Keep the editable block constraints in sync with validateStudyContent.
  String? _issue(StudyBlock block) {
    if (block.type == 'table' &&
        (block.columns.isEmpty ||
            block.columns.length > 8 ||
            block.rows.any((row) => row.length != block.columns.length))) {
      return l10n.studyKnowledgeShape;
    }
    if (block.rows.length > 30 || block.items.length > 30) {
      return l10n.studyKnowledgeRows;
    }
    if ([
      ...block.columns,
      ...block.items,
      ...block.rows.expand((r) => r),
    ].any((value) => utf8.encode(value).length > 8000)) {
      return l10n.studyKnowledgeCell;
    }
    if (utf8.encode(block.text).length +
            utf8.encode(block.hint).length +
            utf8.encode(block.answer).length >
        48000) {
      return l10n.studyKnowledgeLength;
    }
    return null;
  }
}
