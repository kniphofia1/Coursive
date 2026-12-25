import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../core/models.dart' show MediaRef;
import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../player/lecture_player.dart';
import '../plugins/plugin_contributions.dart' show PluginViewPatchScope;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'study_canvas_local_video.dart';
import 'study_document.dart';
import 'study_pdf_selection.dart';

const _linksPath = '/api/sources/links';

mixin CanvasLinkImport on ImportExportBase {
  Future<List<Map>> _linkSources() async => (await widget.api.get(_linksPath) as List).cast<Map>();

  @override
  Future<void> chooseImport() async {
    final sources = _linkSources().catchError((Object _) => <Map>[]);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: Text(l10n.studyLocalMedia),
              onTap: () => Navigator.pop(sheet, 'file'),
            ),
            ListTile(
              key: const ValueKey('study-import-link'),
              leading: const Icon(Icons.add_link),
              title: Text(l10n.studyPasteLink),
              onTap: () => Navigator.pop(sheet, 'link'),
            ),
            FutureBuilder<List<Map>>(
              future: sources,
              builder: (context, snapshot) => Column(
                children: [
                  for (final p in snapshot.data ?? const <Map>[])
                    ListTile(
                      leading: const Icon(Icons.extension_outlined),
                      title: Text('${p['title']}'),
                      onTap: () => Navigator.pop(sheet, 'provider/${p['id']}'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'file') {
      await import();
      return;
    }
    await importMediaLink(selected: choice);
  }

  @override
  Future<void> importMediaLink({String? selected, Uri? pasted, Offset? at}) async {
    final d = document;
    if (d == null || !d.editable(d.activeLayer)) return;
    try {
      List<Map> providers;
      try {
        providers = await _linkSources();
      } catch (_) {
        if (pasted == null) rethrow;
        providers = [];
      }
      if (!context.mounted || document != d) return;
      if (pasted != null && providers.isEmpty) {
        await insertPlainLink(d, pasted, at);
        return;
      }
      if (providers.isEmpty) {
        toast(l10n.studyNoLinkSource, kind: ToastKind.warning);
        return;
      }
      final result = await showDialog<Map>(
        context: context,
        builder: (_) =>
            _ImportLinkDialog(widget.api, providers, initial: pasted?.toString(), selected: selected),
        barrierDismissible: false,
      );
      if (!mounted || result == null || document != d || !d.editable(d.activeLayer)) {
        return;
      }
      if (!d.canAddObjects()) {
        toast(l10n.studyCardLimit, kind: ToastKind.warning);
        return;
      }
      if (pasted != null && result['plain'] == true) {
        await insertPlainLink(d, pasted, at);
        return;
      }
      final timeline = StudyTranscript.read(result['transcript']);
      if (timeline == null || timeline.provider.isEmpty) {
        throw FormatException(l10n.studySelectionChanged);
      }
      final card = StudyCard(
        id: studyId(),
        type: 'text',
        format: 'text',
        generation: 'transcript',
        layer: d.activeLayer,
        title: result['title'],
        rect: Rect.fromCenter(
          center: canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero)),
          width: 520,
          height: 380,
        ),
        text: timeline.cues.map((c) => c.text).join('\n'),
        transcript: timeline,
        mediaRef: result['public_ref'] as MediaRef? ?? MediaRef('provider', timeline.ref,
            provider: timeline.provider, sha256: timeline.digest ?? ''),
      );
      d.checkpoint();
      d.cards.add(card);
      d.changed();
      canvasScope.drawer.revealCard(card);
    } catch (_) {
      if (mounted) toast(l10n.studyMediaFailed, kind: ToastKind.error);
    }
  }

  LecturePlayer? _nativeSession(StudyCard card) {
    if (card.type == 'video') {
      return canvasScope.media.localVideoKeys[card.id]?.currentState?.session;
    }
    final ref = card.transcript?.ref;
    if (ref == null || ref == widget.player?.lectureId) return widget.player;
    for (final entry in canvasScope.media.localVideoKeys.values) {
      final session = entry.currentState?.session;
      if (session?.lectureId == ref) return session;
    }
    return null;
  }

  @override
  StudyCue? selectedCue(StudyCard card, Map data) {
    if (card.transcript case final timeline?) return timeline.find(data);
    if (card.type != 'video' && card.type != 'lecture') return null;
    final player = _nativeSession(card);
    if (player == null || player.lectureId != data['media_ref']) return null;
    final i = player.segmentAt(data['start_ms']);
    if (i < 0 || i >= player.segments.length) return null;
    final s = player.segments[i];
    final cue = StudyCue(s.startMs, s.endMs, s.text);
    return cue.matches(data) ? cue : null;
  }

  @override
  Future<void> replaySubtitle(StudyCard card, StudyCue cue) async {
    if (card.type=='video' && card.mediaRef!=null) {
      await canvasScope.reader.openVideo(card, expanded:false,at:cue.start);
      return;
    }
    final timeline = card.transcript;
    final imported = timeline != null && timeline.provider.isNotEmpty;
    final player = imported ? null : _nativeSession(card);
    if (!imported && player == null) {
      if (timeline == null ||
          !canvasScope.evidence.showCanvasRecording(timeline.ref, cue.start, play: true)) {
        toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
      }
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => PluginViewPatchScope(
        onPatch: canvasScope.scene.pluginPatch,
        child: _SegmentDialog(api: widget.api, card: card, cue: cue, player: player),
      ),
    );
  }

  @override
  Widget liveCaption(StudyCard card, LecturePlayer player) => SafeArea(
    top: false,
    child: Material(
      child: ValueListenableBuilder<Duration>(
        valueListenable: player.position,
        builder: (_, value, child) {
          final ms = value.inMilliseconds;
          final i = player.segmentAt(ms);
          if (i < 0 || i >= player.segments.length) {
            return const SizedBox.shrink();
          }
          final s = player.segments[i];
          if (ms < s.startMs || ms >= s.endMs) return const SizedBox.shrink();
          final cue = StudyCue(s.startMs, s.endMs, s.text);
          return ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 100),
            child: _cueRow(card, player.lectureId, cue),
          );
        },
      ),
    ),
  );

  @override
  Widget transcriptBody(StudyCard card) {
    final timeline = card.transcript!;
    return ListView.builder(
      key: PageStorageKey('transcript/${card.id}'),
      primary: false,
      padding: const EdgeInsets.all(Space.sm),
      itemCount: timeline.cues.length,
      itemBuilder: (_, i) => _cueRow(card, timeline.ref, timeline.cues[i]),
    );
  }

  Widget _cueRow(StudyCard card, String ref, StudyCue cue) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Tooltip(
        message: l10n.studyReplayCue,
        child: TextButton(
          key: ValueKey('replay/${card.id}/${cue.start}'),
          onPressed: () => replaySubtitle(card, cue),
          child: Text(fmtClock(cue.start)),
        ),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: _CueText(card.id, ref, cue),
        ),
      ),
    ],
  );
}

class _ImportLinkDialog extends StatefulWidget {
  const _ImportLinkDialog(this.api, this.providers, {this.initial, this.selected});
  final String? initial, selected;
  final Api api;
  final List<Map> providers;
  @override
  State<_ImportLinkDialog> createState() => _ImportLinkDialogState();
}

class _ImportLinkDialogState extends State<_ImportLinkDialog> {
  late String provider =
      (widget.providers.where((p) => 'provider/${p["id"]}' == widget.selected).firstOrNull ??
      widget.providers.first)['id'];
  late final input = TextEditingController(text: widget.initial);
  final cancel = Completer<void>();
  bool cloud = false, cache = false, busy = false;
  String? error;
  @override
  void dispose() {
    if (!cancel.isCompleted) cancel.complete();
    input.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (busy || input.text.trim().isEmpty) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.api.importLink({
        'provider': provider,
        'url': input.text.trim(),
        'allow_cloud': cloud,
        'cache_video': cache,
      }, cancel.future);
      if (mounted && !cancel.isCompleted) {
        final source=MediaRef.publicLink(Uri.tryParse(input.text.trim()));
        Navigator.pop(context, {...result, 'public_ref':?source});
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = l10n.studyMediaFailed;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      title: Text(l10n.studyPasteLink),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButton<String>(
                isExpanded: true,
                value: provider,
                items: [
                  for (final p in widget.providers)
                    DropdownMenuItem<String>(value: p['id'], child: Text(p['title'])),
                ],
                onChanged: busy ? null : (id) => setState(() => provider = id!),
              ),
              TextField(
                key: const ValueKey('link-input'),
                enabled: !busy,
                controller: input,
                autofocus: true,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(labelText: l10n.studyLinkInput),
                onSubmitted: (_) => _submit(),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: cloud,
                title: Text(l10n.studyLinkCloud),
                onChanged: busy ? null : (v) => setState(() => cloud = v == true),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: cache,
                title: Text(l10n.studyLinkVideo),
                onChanged: busy ? null : (v) => setState(() => cache = v == true),
              ),
              if (busy) const LinearProgressIndicator(),
              if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (!cancel.isCompleted) cancel.complete();
            Navigator.pop(context);
          },
          child: Text(l10n.commonCancel),
        ),
        if (widget.initial != null)
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context, {'plain': true}),
            child: Text(l10n.studyPlainLink),
          ),
        FilledButton(
          key: const ValueKey('link-submit'),
          onPressed: busy ? null : _submit,
          child: Text(l10n.studyLinkSubmit),
        ),
      ],
    ),
  );
}

class _CueText extends StatelessWidget {
  const _CueText(this.card, this.ref, this.cue);
  final StudyCue cue;
  final String card, ref;
  @override
  Widget build(BuildContext context) => SelectableText(
    cue.text,
    key: ValueKey((card, ref, cue.start, cue.text)),
    contextMenuBuilder: (_, state) {
      final selection = state.textEditingValue.selection;
      return passageSelectionToolbar(
        context,
        cue.selection(card, ref, selection.start, selection.end),
        state.contextMenuAnchors,
        state.contextMenuButtonItems,
      );
    },
  );
}

class _SegmentDialog extends StatefulWidget {
  const _SegmentDialog({required this.api, required this.card, required this.cue, required this.player});
  final Api api;
  final StudyCard card;
  final StudyCue cue;
  final LecturePlayer? player;
  @override
  State<_SegmentDialog> createState() => _SegmentDialogState();
}

class _SegmentDialogState extends State<_SegmentDialog> {
  final video = GlobalKey<CanvasLocalVideoState>();
  bool armed = false, loop = false, failed = false;
  LecturePlayer? get player => widget.player ?? video.currentState?.session;
  @override
  void initState() {
    super.initState();
    if (widget.player != null) {
      widget.player!.position.addListener(_position);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _play();
      });
    }
  }

  @override
  void dispose() {
    widget.player?.position.removeListener(_position);
    // The canvas owns the borrowed lecture player. Only _LocalVideo owns
    // a session here, and closes it on disposal.
    armed = false;
    super.dispose();
  }

  Future<void> _play() async {
    if (!mounted) return;
    final p = player;
    if (p == null) return;
    final duration = p.duration.inMilliseconds;
    if (duration > 0 && widget.cue.start >= duration) {
      armed = false;
      setState(() => failed = true);
      return;
    }
    armed = true;
    try {
      await p.playFrom(widget.cue.start);
      if (!mounted) return;
      if (p.error == null) {
        _tick(p.position.value.inMilliseconds);
        return;
      }
    } catch (_) {
      if (!mounted) return;
    }
    armed = false;
    setState(() => failed = true);
  }

  void _position() => _tick(widget.player!.position.value.inMilliseconds);
  void _tick(int ms) {
    if (!mounted || !armed) return;
    final p = player;
    if (p == null) return;
    final duration = p.duration.inMilliseconds;
    final end = duration > 0 ? math.min(widget.cue.end, duration) : widget.cue.end;
    if (ms < end) return;
    armed = false;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || armed || p.position.value.inMilliseconds < end) return;
      await p.pause();
      if (mounted && loop && !armed) await _play();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.card.transcript;
    final ref = t?.ref ?? widget.player!.lectureId;
    return AlertDialog(
      title: Text(widget.card.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.player == null)
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: CanvasLocalVideo(
                    key: video,
                    api: widget.api,
                    title: widget.card.title,
                    url: widget.api.uri('$_linksPath/stream', {
                      ...t!.media,
                      'token': widget.api.token,
                    }).toString(),
                    initialMs: widget.cue.start,
                    prepare: () async => true,
                    linked: () async => null,
                    rate: null,
                    onRate: (_) {},
                    focused: false,
                    onReady: _play,
                    onPosition: _tick,
                  ),
                ),
              const SizedBox(height: Space.md),
              _CueText(widget.card.id, ref, widget.cue),
              if (failed) Text(l10n.studyVideoUnavailable),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.studyLoopCue),
                value: loop,
                onChanged: (value) => setState(() => loop = value),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton.icon(
          key: const ValueKey('replay-cue'),
          onPressed: _play,
          icon: const Icon(Icons.replay),
          label: Text(l10n.studyReplayCue),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonClose)),
      ],
    );
  }
}
