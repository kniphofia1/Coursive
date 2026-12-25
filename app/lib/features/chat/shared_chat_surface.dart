import 'package:flutter/material.dart';

import '../assistant/attachment_composer.dart';
import '../assistant/attachment_preview.dart';
import 'chat_session_adapter.dart';

import 'chat_message_view.dart';

class SharedChatSurface<T> extends StatelessWidget {
  const SharedChatSurface({
    super.key,
    required this.session,
    required this.controller,
    this.empty,
    this.padding = EdgeInsets.zero,
    this.shrinkWrap = false,
    this.anchored = false,
  });
  final ChatSessionAdapter<T> session;
  final ScrollController controller;
  final Widget? empty;
  final EdgeInsets padding;
  final bool shrinkWrap;

  /// A canvas drawer pins arbitrary anchors and needs its full column mounted.
  final bool anchored;
  @override
  Widget build(BuildContext context) {
    final count = session.rows.length;
    Widget buildRow(BuildContext context, int i) {
      final row = session.project(i);
      final value = session.rows[i];
      final files = session.files(value);
      final actions = row.links?.owner;
      return Semantics(
        container: true,
        liveRegion: i == count - 1 && (row.streaming || session.running(value)),
        child: ChatMessageView(
          model: row,
          busy: session.busy,
          attachments: files.isEmpty
              ? null
              : AttachmentChips(
                  session.api,
                  files,
                  space: session.space,
                  canvas: session.canvas,
                  place: actions?.placeChatCards,
                  contains: actions?.hasChatCard,
                  remove: session.busy ? null : (file) => session.detach(value, file),
                ),
        ),
      );
    }

    if (anchored) {
      return SingleChildScrollView(
        controller: controller,
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (count == 0 && empty != null) empty!,
            for (var i = 0; i < count; i++) buildRow(context, i),
          ],
        ),
      );
    }
    if (count == 0 && empty != null) return empty!;
    return ListView.builder(
      controller: controller,
      reverse: true,
      shrinkWrap: shrinkWrap,
      padding: padding,
      itemCount: count,
      itemBuilder: (context, i) => buildRow(context, count - i - 1),
    );
  }
}

class SharedChatComposer<T> extends StatelessWidget {
  const SharedChatComposer({
    super.key,
    required this.session,
    required this.input,
    required this.child,
    this.place,
  });
  final ChatSessionAdapter<T> session;
  final TextEditingController input;
  final Widget child;
  final PlaceCards? place;
  @override
  Widget build(BuildContext context) => AttachmentComposer(
    api: session.api,
    thread: session.thread,
    core: session.core,
    input: input,
    canvas: session.canvas,
    space: session.space,
    place: place,
    child: child,
  );
}
