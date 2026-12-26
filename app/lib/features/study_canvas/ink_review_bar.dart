import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'canvas_actions.dart';
import 'canvas_ports.dart';
import 'handwriting_fonts.dart';
import 'study_document.dart';

class InkReviewBar extends StatelessWidget {
  const InkReviewBar(this.scope, {super.key});
  final CanvasScope scope;
  @override
  Widget build(BuildContext context) {
    final d = scope.document!, r = d.review;
    if (r.saved.isEmpty && !r.busy && r.preview == null) return const SizedBox.shrink();
    final fonts = HandwritingFontManager.instance;
    final groups = r.preview;
    void refresh() {
      d.refreshReview();
    }

    void cancel() {
      r.cancel?.call();
      r.reset();
      refresh();
    }

    void change(InkBeautifyGroup Function(InkBeautifyGroup) f) {
      r.preview = r.preview!.map(f).toList();
      refresh();
    }

    void apply({bool restore = false}) {
      if (scope.input.drawingPointer != null || scope.edits.transformSession != null) {
        scope.toast(l10n.canvasBusy);
        return;
      }
      if (!d.applyInkReview(restore: restore)) {
        scope.toast(l10n.studySelectionChanged);
        cancel();
        return;
      }
      scope.edits.clearSelection();
      unawaited(scope.mount.flush());
    }

    Widget hold() => Listener(
      onPointerDown: (_) {
        r.compare = true;
        refresh();
      },
      onPointerUp: (_) {
        r.compare = false;
        refresh();
      },
      onPointerCancel: (_) {
        r.compare = false;
        refresh();
      },
      child: OutlinedButton(onPressed: () {}, child: Text(l10n.inkBeautyHold)),
    );
    final editing = groups != null && groups.any((g) => r.owner(g.sourceStrokeIds.first) != null);
    final count = groups?.fold<int>(0, (n, g) => n + g.item.uncertainSpans.length) ?? 0;
    final style = groups?.firstOrNull?.mode;
    final font = groups?.firstOrNull?.fontFamily;
    final local = groups?.any((g) => g.item.kind == 'text' && g.item.text.isEmpty) ?? false;
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(18),
      color: Theme.of(context).colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            if (r.busy) ...[
              const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              Text(l10n.inkBeautyBusy),
            ] else if (groups == null)
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: true, label: Text(l10n.inkBeautyRaw)),
                  ButtonSegment(value: false, label: Text(l10n.inkBeautyClean)),
                ],
                selected: {r.original},
                onSelectionChanged: (_) => canvasActions(scope).execute('canvas/ink-view'),
              )
            else ...[
              if (local)
                Text(l10n.inkBeautyAligned)
              else
                DropdownButton<InkStyle>(
                  value: style,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final m in InkStyle.values)
                      DropdownMenuItem(
                        value: m,
                        child: Text(switch (m) {
                          InkStyle.aligned => l10n.inkBeautyAligned,
                          InkStyle.handwritten => l10n.inkBeautyHand,
                          InkStyle.print => l10n.inkBeautyPrint,
                        }),
                      ),
                  ],
                  onChanged: (m) => change((g) => g.copy(mode: m)),
                ),
              if (style == InkStyle.handwritten && groups.any((g) => g.item.kind == 'text'))
                ListenableBuilder(
                  listenable: fonts,
                  builder: (_, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButton<String>(
                        key: const ValueKey('ink-review-font'),
                        value: font,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final id in HandwritingFontManager.digests.keys)
                            DropdownMenuItem(
                              value: id,
                              child: Text(
                                HandwritingFontManager.name(id),
                                style: TextStyle(fontFamily: fonts.family(id)),
                              ),
                            ),
                        ],
                        onChanged: (id) => change((g) => g.copy(fontFamily: id)),
                      ),
                      if (fonts.busy(font!))
                        const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      if (fonts.failed.contains(font))
                        IconButton(
                          tooltip: l10n.inkBeautyFallback,
                          onPressed: () => fonts.ensure(font),
                          icon: const Icon(Icons.cloud_off_outlined),
                        ),
                    ],
                  ),
                ),
              if (groups.any((g) => g.item.kind == 'shape'))
                FilterChip(
                  label: Text(l10n.inkBeautySketch),
                  selected: groups.any((g) => g.item.sketch),
                  onSelected: (v) =>
                      change((g) => g.item.kind == 'shape' ? g.copy(item: g.item.copy(sketch: v)) : g),
                ),
              if (!local && groups.any((g) => g.item.text.isNotEmpty))
                TextButton.icon(
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(count > 0 ? l10n.inkBeautyUncertain(count) : l10n.inkBeautyReview),
                  onPressed: () => _correct(context, d),
                ),
              hold(),
              if (editing) ...[
                IconButton(
                  tooltip: l10n.inkBeautyRaw,
                  icon: Icon(groups.first.original ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => change((g) => g.copy(original: !groups.first.original)),
                ),
                TextButton(onPressed: () => apply(restore: true), child: Text(l10n.inkBeautyUndo)),
              ],
            ],
            if (r.busy || groups != null) TextButton(onPressed: cancel, child: Text(l10n.commonCancel)),
            if (groups != null) FilledButton(onPressed: apply, child: Text(l10n.inkBeautyApply)),
          ],
        ),
      ),
    );
  }

  Future<void> _correct(BuildContext context, StudyDocument d) async {
    final groups = d.review.preview!;
    final entries = groups.where((g) => g.item.text.isNotEmpty).toList()
      ..sort((a, b) => b.item.uncertainSpans.length.compareTo(a.item.uncertainSpans.length));
    final values = <String, String>{};
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.inkBeautyReview),
        content: SizedBox(
          width: 460,
          child: Form(
            key: form,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final g in entries)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: TextFormField(
                      initialValue: g.item.text,
                      maxLines: null,
                      decoration: InputDecoration(
                        border: const OutlineInputBorder(),
                        labelText: g.item.kind == 'math' ? 'LaTeX' : null,
                        helperText: g.item.uncertainSpans.isEmpty ? null : g.item.uncertainSpans.join(' · '),
                      ),
                      validator: (s) => s == null || s.trim().isEmpty || utf8.encode(s).length > 8192
                          ? l10n.inkBeautyReview
                          : null,
                      onSaved: (s) => values[g.id] = s!,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                form.currentState!.save();
                Navigator.pop(ctx, true);
              }
            },
            child: Text(l10n.commonSave),
          ),
        ],
      ),
    );
    if (ok != true || !scope.mounted || scope.document != d || groups != d.review.preview) return;
    d.review.preview = [for (final g in groups) g.copy(item: g.item.copy(correction: values[g.id]))];
    d.refreshReview();
  }
}
