import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/tokens.dart';
import '../fabric_context.dart';

/// Suggested next steps as a row of assist chips, without a component frame.
Widget fabricActions(BuildContext context, FabricBinding view) {
  final host = view.host;
  final chips = <Widget>[];
  for (final (kind, text) in view.block.fields) {
    if (text.isEmpty) continue;
    VoidCallback? action;
    IconData? icon;
    var label = text;
    switch (kind) {
      case 'ask':
        icon = Icons.chat_bubble_outline_rounded;
        if (host.onAskFollowup != null) {
          action = () => host.onAskFollowup!(text);
        }
      case 'seek':
        icon = Icons.play_circle_outline_rounded;
        final clock = RegExp(r'^\[?(\d{1,2}:[0-5]\d(?::[0-5]\d)?)\]?(?:\s|$)')
            .firstMatch(text);
        if (clock != null && host.onSeek != null) {
          final seconds = clock[1]!
              .split(':')
              .fold(0, (a, b) => a * 60 + int.parse(b));
          action = () => host.onSeek!(seconds);
        }
      case 'open_source':
        icon = Icons.format_quote_rounded;
        final head = text.split(RegExp(r'\s+')).first;
        final id = head.replaceAll(RegExp(r'^\[\[e:|\]\]$'), '');
        // The ID is for the host; the reader sees the words after it.
        final rest = text.substring(head.length).trim();
        label = rest.isEmpty ? l10n.fabricOpenSource : rest;
        if (RegExp(r'^[\w-]{1,12}$').hasMatch(id) &&
            host.onFollowEvidence != null) {
          action = () => host.onFollowEvidence!(id);
        }
    }
    if (action != null) {
      chips.add(
        ActionChip(
          visualDensity: VisualDensity.compact,
          backgroundColor: Theme.of(context).colorScheme.onSurface
              .withValues(alpha: .04),
          avatar: Icon(icon, size: 18),
          label: Text(label, overflow: TextOverflow.ellipsis),
          onPressed: action,
        ),
      );
    }
  }
  if (chips.isEmpty) return const SizedBox.shrink();
  return Wrap(spacing: Space.sm, runSpacing: Space.sm, children: chips);
}
