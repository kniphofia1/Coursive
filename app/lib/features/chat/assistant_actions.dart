import '../../widgets/ui_fabric/fabric_fallback.dart';
import 'chat_turn_actions.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/chat_core.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../assistant/assistant_controller.dart';
import '../../l10n/l10n.dart';

class AssistantTurnActions extends StatefulWidget {
  const AssistantTurnActions({super.key, required this.reply, required this.user});
  final ChatMessage? user;
  final ChatMessage reply;
  @override
  State<AssistantTurnActions> createState() => _TurnActionsState();
}

class _TurnActionsState extends State<AssistantTurnActions> {
  bool working = false;
  Future<void> _run(List<ChatBlock> blocks, bool undo) async {
    final a = context.read<AssistantController>();
    final selected = blocks.toSet();
    setState(() => working = true);
    try {
      if (!undo) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => StatefulBuilder(
            builder: (c, update) => AlertDialog(
              title: Text(l10n.chatBatch),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final b in blocks)
                      CheckboxListTile(
                        value: selected.contains(b),
                        title: Text('${b.proposal?['title'] ?? b.name}'),
                        onChanged: (v) => update(() {
                          if (v == true) {
                            selected.add(b);
                          } else {
                            selected.remove(b);
                          }
                        }),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: Text(l10n.commonCancel)),
                FilledButton(
                  onPressed: selected.isEmpty ? null : () => Navigator.pop(c, true),
                  child: Text(l10n.chatBatch),
                ),
              ],
            ),
          ),
        );
        if (ok != true || !mounted) return;
      }
      for (final b in undo ? blocks.reversed : blocks) {
        if (!selected.contains(b)) continue;
        if (undo) {
          if (b.proposal != null) {
            await a.undoProposal(b);
          } else {
            await a.undoApplied(b);
          }
        } else {
          await a.applyProposal(b);
        }
      }
    } catch (e) {
      if (mounted) {
        showToast(context, errorText(e, fallback: l10n.chatBatchFailed), kind: ToastKind.error);
      }
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final blocks = widget.reply.blocks;
    final pending = blocks
        .where((b) => b.proposal?['state'] == 'pending' && b.proposal?['undoable'] == true)
        .toList();
    final applied = blocks
        .where(
          (b) =>
              b.proposal?['state'] == 'applied' && b.proposal?['undoable'] == true ||
              b.proposal == null &&
                  (b.appOp?['proposal_id'] ?? '').toString().isNotEmpty &&
                  b.appOp?['undone'] != true,
        )
        .toList();
    final a = context.watch<AssistantController>();
    final msg = widget.reply;
    final user = widget.user;
    final branch = user == null ? null : a.branchOf(user);
    final busy = working || a.busy || a.loadingSession;
    final text = msg.blocks.where((b) => b.kind == 'text').map((b) => b.text).join('\n\n');
    final u = msg.usage;
    final meta = [
      if (msg.model != null) msg.model!.split('/').last,
      if (u != null) '${u['input'] ?? 0}→${u['output'] ?? 0} tokens',
    ].join(' · ');
    return ChatTurnActions(
      key: const ValueKey('assistant-turn-actions'),
      busy: busy,
      versions: List<String>.from(branch?['versions'] ?? const []),
      index: branch?['version'] ?? 0,
      copy: text.isEmpty
          ? null
          : () async {
              try {
                await Clipboard.setData(ClipboardData(text: portableAnswerMarkdown(text)));
                if (context.mounted) {
                  showToast(context, l10n.commonCopied, kind: ToastKind.success);
                }
              } catch (error) {
                if (context.mounted) {
                  showToast(context, errorText(error), kind: ToastKind.error);
                }
              }
            },
      select: (leaf) async {
        // A session reload unmounts this row before the request completes.
        final toast = Toast.of(context);
        try {
          await a.switchBranch(leaf);
        } catch (_) {
          toast.show(ToastMessage(l10n.chatBranchFailed, kind: ToastKind.error));
        }
      },
      retry: user == null ? null : () => a.submitTurn(user.text, replace: user),
      edit: user == null
          ? null
          : () async {
              final text = await editChatQuestion(context, user.text);
              if (text != null && context.mounted) {
                await a.submitTurn(text, replace: user);
              }
            },
      batch: [
        if (pending.length > 1)
          TextButton(onPressed: busy ? null : () => _run(pending, false), child: Text(l10n.chatBatch)),
        if (applied.length > 1)
          TextButton(onPressed: busy ? null : () => _run(applied, true), child: Text(l10n.chatUndoBatch)),
      ],
      trailing: [
        if (meta.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: Space.xs),
            child: Text(
              meta,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: Theme.of(context).colorScheme.outline),
            ),
          ),
      ],
    );
  }
}
