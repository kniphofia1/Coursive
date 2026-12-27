import '../../core/api.dart' show errorText;
import 'canvas_ports.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'study_card.dart';
import 'study_document.dart';

mixin StudyCardMemory on EditingBase {
  @override
  Future<void> editCardMemory(StudyCard card) async {
    final Map memory;
    try {
      memory = ((await widget.api.canvasMemory(canvasId) as Map)['cards'] as Map?)?[card.id] ?? const {};
    } catch (e) {
      if (mounted) toast(l10n.commonActionFailed(errorText(e)), kind: ToastKind.error);
      return;
    }
    if (!context.mounted) return;
    final changes = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _CardMemoryDialog(title: card.title, memory: memory),
    );
    if (changes == null || changes.isEmpty || !mounted) return;
    try {
      await widget.api.patchCardMemory(canvasId, card.id, changes);
      if (mounted && changes.containsKey('mastery')) await canvasScope.evidence.refreshMastery();
    } catch (e) {
      if (mounted) toast(l10n.commonSaveFailed(errorText(e)), kind: ToastKind.error);
    }
  }
}

class _CardMemoryDialog extends StatefulWidget {
  const _CardMemoryDialog({required this.title, required this.memory});
  final String title;
  final Map memory;
  @override
  State<_CardMemoryDialog> createState() => _CardMemoryDialogState();
}

class _CardMemoryDialogState extends State<_CardMemoryDialog> {
  late final summary = TextEditingController(text: widget.memory['summary'] as String? ?? '');
  late final questions = TextEditingController(
    text: (widget.memory['open_questions'] as List? ?? []).join('\n'),
  );
  late String mastery = widget.memory['mastery'] as String? ?? '';

  @override
  void dispose() {
    summary.dispose();
    questions.dispose();
    super.dispose();
  }

  Map<String, dynamic> changes() {
    final asked = questions.text.split('\n').map((q) => q.trim()).where((q) => q.isNotEmpty).toList();
    return {
      if (summary.text.trim() != (widget.memory['summary'] ?? '')) 'summary': summary.text.trim(),
      if (mastery != (widget.memory['mastery'] ?? '')) 'mastery': mastery,
      if (!listEquals(asked, [...(widget.memory['open_questions'] as List? ?? [])])) 'open_questions': asked,
    };
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.studyCardMemory),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: Space.xs),
            Text(l10n.studyCardMemoryHint, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: Space.md),
            TextField(
              controller: summary,
              maxLines: 3,
              maxLength: 2000,
              decoration: InputDecoration(labelText: l10n.studyCardMemorySummary),
            ),
            const SizedBox(height: Space.sm),
            Text(l10n.studyCardMemoryMastery, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: Space.xs),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [
                for (final (value, label) in [
                  ('', l10n.studyMasteryNone),
                  ('learning', l10n.studyMasteryLearning),
                  ('review', l10n.studyMasteryReview),
                  ('mastered', l10n.studyMasteryMastered),
                ])
                  ButtonSegment(value: value, label: Text(label)),
              ],
              selected: {mastery},
              onSelectionChanged: (v) => setState(() => mastery = v.first),
            ),
            const SizedBox(height: Space.md),
            TextField(
              controller: questions,
              minLines: 2,
              maxLines: 5,
              decoration: InputDecoration(labelText: l10n.studyCardMemoryQuestions),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
      FilledButton(onPressed: () => Navigator.pop(context, changes()), child: Text(l10n.commonSave)),
    ],
  );
}
