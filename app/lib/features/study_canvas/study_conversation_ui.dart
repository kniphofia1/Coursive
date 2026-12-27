import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import '../chat/chat_turn_actions.dart';
import '../../core/api.dart';
import '../../core/chat_core.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide DrawerController;
import 'package:shared_preferences/shared_preferences.dart';

import 'study_card.dart';
import 'study_conversation_card.dart';
import 'study_document.dart';
import 'study_edge_dock.dart';

mixin StudyModules on DrawerBase {
  @override
  Map<String, dynamic> selectedQuery() {
    final selected = {
      ...canvasScope.edits.selection,
      if (canvasScope.edits.detail.objectId != null) canvasScope.edits.detail.objectId!,
    };
    final ids = [
      for (final card in document!.cards)
        if (selected.contains(card.id) && document!.visible(card.layer)) card.id,
    ];
    return {
      'revision': document!.revision,
      'objects': ids,
      'selection': canvasScope.edits.detail.objectId != null || canvasScope.edits.detail.strokeIds.isNotEmpty
          ? canvasScope.edits.detail.json()
          : <String, dynamic>{},
      'selections': {
        if (canvasScope.edits.detail.objectId?.isNotEmpty == true &&
            canvasScope.edits.detail.strokeIds.isEmpty)
          canvasScope.edits.detail.objectId!: canvasScope.edits.detail.json(),
      },
      'object_pages': {
        for (final card in document!.cards)
          if (selected.contains(card.id) && document!.visible(card.layer) && card.type == 'pdfdoc')
            card.id: card.page,
      },
      'include_video': ids.contains('lecture'),
      'video_ms': widget.playheadMs,
      'object_video_ms': {
        for (final id in ids)
          if (canvasScope.media.localVideoTimes.containsKey(id)) id: canvasScope.media.localVideoTimes[id],
      },
    };
  }

  @override
  /// Opens the current conversation card or starts one beside the selection.
  Future<void> openConversation({bool newConversation = false, bool bind = true}) async {
    await startConversation(
      bind: bind,
      allowImages:
          bind &&
          canvasScope.edits.regionSelection != null &&
          (canvasScope.edits.hasSelectedImage || canvasScope.edits.detail.strokeIds.isNotEmpty),
    );
  }

  @override
  /// Bind the card to the current conversation or a new one.
  Future<void> chooseConversation(StudyCard source, {bool newConversation = false}) async {
    canvasScope.edits.selection
      ..clear()
      ..add(source.id);
    canvasScope.edits.detail.clear();
    canvasScope.edits.regionSelection = null;
    canvasScope.edits.selectionPolygon = [];
    await openConversation(newConversation: newConversation);
  }

  @override
  Future<void> courseMaterials() async {
    final course = widget.ctl.lecture?.courseId;
    if (course == null) {
      toast('课程信息尚未加载，请稍后重试');
      return;
    }
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) => _CourseMaterials(api: widget.api, course: course, current: widget.ctl.lectureId),
    );
    if (chosen != null && mounted) {
      await canvasScope.transfer.import(courseware: chosen, wholeCourse: true);
    }
  }

  @override
  Future<void> loadLayout() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final raw = prefs.getString('study.notein-layout.v2');
    if (raw == null) return;
    try {
      final data = jsonDecode(raw) as Map;
      update(() {
        canvasScope.tools.paperStyle = const {'blank', 'ruled', 'dots', 'grid'}.contains(data['paper'])
            ? '${data['paper']}'
            : 'ruled';
        canvasScope.tools.paperColor = paperColors.containsKey(data['paper_color'])
            ? data['paper_color'] as int
            : 0xffffffff;
        canvasScope.bars.dockSmall = data['pens_small'] == true;
        canvasScope.tools.penPlacement = StudyDockPlacement.parse(
          data['pens'],
          canvasScope.tools.penPlacement,
        );
        canvasScope.tools.aiPlacement = StudyDockPlacement.parse(data['ai'], canvasScope.tools.aiPlacement);
      });
    } catch (_) {
      /* Layout preferences are independent of the course document. */
    }
  }

  @override
  Future<void> saveLayout() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
      'study.notein-layout.v2',
      jsonEncode({
        'paper': canvasScope.tools.paperStyle,
        'paper_color': canvasScope.tools.paperColor,
        'pens': canvasScope.tools.penPlacement.json(),
        'ai': canvasScope.tools.aiPlacement.json(),
        'pens_small': canvasScope.bars.dockSmall,
      }),
    );
  }

  @override
  Future<void> videoModules() async {
    final action = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('视频模块'),
        children: [
          if (widget.onClassic != null)
            SimpleDialogOption(onPressed: () => Navigator.pop(c, 'classic'), child: Text(l10n.studyClassic)),
          if (!widget.standalone)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, 'lecture'),
              child: Text(
                document!.cards.any((c) => c.type == 'lecture') ? '定位当前课程视频' : l10n.studyAddLectureCard,
              ),
            ),
          SimpleDialogOption(onPressed: () => Navigator.pop(c, 'import'), child: const Text('导入本地视频')),
          SimpleDialogOption(onPressed: () => Navigator.pop(c, 'course'), child: const Text('从课程资料选择视频')),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'classic') widget.onClassic?.call();
    if (action == 'import') await canvasScope.transfer.import();
    if (action == 'course') await courseMaterials();
    if (action == 'lecture') {
      final d = document!;
      var card = d.cards.where((c) => c.type == 'lecture').firstOrNull;
      if (card == null) {
        if (!d.editable(d.activeLayer)) {
          toast(l10n.studyLayerUnavailable, kind: ToastKind.warning);
          return;
        }
        if (!d.canAddObjects()) {
          toast(l10n.studyCardLimit, kind: ToastKind.warning);
          return;
        }
        card = StudyCard(
          id: 'lecture',
          type: 'lecture',
          layer: d.activeLayer,
          title: l10n.studyBoundLecture,
          rect: Rect.fromCenter(
            center: canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero)),
            width: 880,
            height: 550,
          ),
        );
        d.checkpoint();
        d.cards.add(card);
        d.changed();
      }
      document!.camera = canvasScope.viewport.size.center(Offset.zero) - card.rect.center * document!.zoom;
      canvasScope.viewport.cameraChanged();
    }
  }
}

class _CourseMaterials extends StatefulWidget {
  const _CourseMaterials({required this.api, required this.course, required this.current});
  final Api api;
  final String course, current;
  @override
  State<_CourseMaterials> createState() => _CourseMaterialsState();
}

class _CourseMaterialsState extends State<_CourseMaterials> {
  List<Map>? items;
  String? error;
  String filter = '';
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      items = null;
      error = null;
    });
    try {
      final out = await widget.api.libraryCatalog(courseId: widget.course);
      if (mounted) setState(() => items = (out as List).cast<Map>());
    } catch (e) {
      if (mounted) setState(() => error = errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<Map>>{};
    for (final item in items ?? <Map>[]) {
      if (!'${item['name']}'.toLowerCase().contains(filter.toLowerCase())) {
        continue;
      }
      final group = '${item['lecture'] ?? '课程公共资料'}';
      (groups[group] ??= []).add(item);
    }
    return AlertDialog(
      title: const Text('本课程全部资料'),
      content: SizedBox(
        width: 680,
        height: 460,
        child: Column(
          children: [
            TextField(
              onChanged: (v) => setState(() => filter = v),
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索文件名 · 按课次分组'),
            ),
            Expanded(
              child: error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(error!),
                          TextButton(onPressed: load, child: const Text('重试')),
                        ],
                      ),
                    )
                  : items == null
                  ? const Center(child: CircularProgressIndicator())
                  : items!.isEmpty
                  ? const Center(child: Text('这门课程还没有本地资料。可先在资料库下载，或通过“文件”导入。'))
                  : ListView(
                      children: [
                        for (final group in groups.entries) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 18, bottom: 4),
                            child: Text(group.key, style: const TextStyle(fontWeight: FontWeight.bold)),
                          ),
                          for (final item in group.value)
                            ListTile(
                              dense: true,
                              title: Text('${item['name']}'),
                              subtitle: Text(
                                '${item['file_type']} ${item['lecture_id'] == widget.current ? ' · 当前课次' : ''}',
                              ),
                              trailing:
                                  const {
                                    'pdf',
                                    'png',
                                    'jpg',
                                    'jpeg',
                                    'webp',
                                    'txt',
                                    'md',
                                    'markdown',
                                    'mp4',
                                    'mov',
                                    'mkv',
                                    'webm',
                                  }.contains(item['file_type'])
                                  ? TextButton(
                                      onPressed: () => Navigator.pop(context, item['path']),
                                      child: const Text('放入画布'),
                                    )
                                  : const Text('暂不支持此格式', style: TextStyle(fontSize: 11)),
                            ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
    );
  }
}

class CanvasConversationBody extends StatelessWidget {
  const CanvasConversationBody({super.key, required this.owner, required this.card, this.initial});
  final CanvasScope owner;
  final StudyCard card;
  final Map? initial;
  @override
  Widget build(BuildContext context) {
    final session = owner.drawer.openThreadSession(card, initial);
    return ListenableBuilder(listenable: session, builder: (context, _) => session.view(context));
  }
}

mixin CanvasThreadPresentation on CanvasThreadSessionBase {
  @override
  Widget view(BuildContext context) {
    final ready = data != null;
    final sources = preview?['sources'] as List? ?? const [];
    final hasOriginalImage = sources.any(
      (s) =>
          const {'pdf', 'pdfdoc', 'image'}.contains(s['kind']) &&
          ((s['anchor'] as Map?)?['region'] as List? ?? []).isEmpty,
    );
    final scope = ready ? '${data!['context_scope']}' : 'selected';
    return CanvasConversationCardView(
      owner: owner,
      thread: threadCard,
      core: core,
      detachFile: (turn, file) async {
        if (busy || !turns.contains(turn)) return false;
        final previous = turn['files'] as List;
        change(() {
          busy = true;
          turn['files'] = List.of(previous)..remove(file);
        });
        try {
          if (await save()) return true;
          turn['files'] = previous;
          return false;
        } finally {
          if (mounted) change(() => busy = false);
        }
      },
      input: input,
      attachments: ready ? attachments : const [],
      pendingSnapshots: pendingSnapshots,
      contextScope: scope,
      onContextScope: ready && !busy && !owner.widget.standalone ? setCourseScope : null,
      onSnapshotRetry: attachSnapshot,
      onRemoveAttachment: (a) {
        change(() => attachments.remove(a));
        unawaited(save());
      },
      onRemovePending: (a) {
        if (!a.uploading) change(() => pendingSnapshots.remove(a));
      },
      turns: ready ? turns : const [],
      asideAnswerVersion: asideAnswerVersion,
      sources: sources,
      busy: busy,
      loading: loading || (!ready && error == null),
      live: live,
      error: error ?? referenceNotice,
      onSend: (_) => start(),
      onStop: stop,
      onRetry: (turn) => start(retry: turn),
      branchActions: (turn) {
        final versions = core.store.versions(turns, turn);
        return ChatBranch(
          versions: versions,
          index: versions.indexOf(turn['id']),
          busy: busy,
          select: (id) async {
            if (busy || !turns.contains(turn)) return;
            final old = List.of(turns);
            final before = core.store.snapshot(old);
            change(() {
              busy = true;
              core.store.select(turns, turn, id);
            });
            try {
              if (!await save()) {
                core.store.restore(before);
                data!.addAll(before);
                summarize();
              }
            } finally {
              if (mounted) change(() => busy = false);
            }
          },
          retry: () => start(retry: turn),
          edit: () async {
            final value = await editChatQuestion(context, turn['question']);
            if (mounted && value != null) {
              await start(retry: turn, question: value);
            }
          },
        );
      },
      onRemoveSource: removeSource,
      onEditVideo: editVideo,
      onPickSources: ready ? pickSources : load,
      onInspectSources: preview == null ? null : inspectSources,
      allowImages:
          ready &&
              (attachments.isEmpty || hasOriginalImage) &&
              pendingSnapshots.isEmpty &&
              (visuals.isNotEmpty ||
                  data!['allow_images'] == true ||
                  sources.any(
                    (s) =>
                        const {'pdf', 'pdfdoc', 'image', 'ink', 'video'}.contains(s['kind']) ||
                        ((s['anchor'] as Map?)?['region'] as List? ?? []).isNotEmpty,
                  ))
          ? data!['allow_images'] == true
          : null,
      onAllowImages: (v) async {
        change(() => data!['allow_images'] = v);
        if (v && attachments.isEmpty) await captureBound();
        unawaited(save());
      },
      onDraft: () {
        saveTimer?.cancel();
        saveTimer = Timer(const Duration(milliseconds: 500), save);
      },
      onDrop: (id) {
        if (!ready || !owner.document!.cards.any((c) => c.id == id)) return;
        owner.edits.selection
          ..clear()
          ..add(id);
        owner.edits.detail.clear();
        owner.edits.regionSelection = null;
        bind(owner.drawer.selectedQuery(), []);
      },
    );
  }

  @override
  Future<void> editVideo(Map source) async {
    final a = source['anchor'] as Map;
    final from = TextEditingController(text: ((a['time_start_ms'] as num? ?? 0) / 1000).toStringAsFixed(1));
    final to = TextEditingController(text: ((a['time_end_ms'] as num? ?? 60000) / 1000).toStringAsFixed(1));
    String? invalid;
    final range = await showDialog<List<int>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: const Text('指定视频区间 · 最多 180 秒'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: from,
                  decoration: const InputDecoration(labelText: '开始时间（秒）'),
                ),
                TextField(
                  controller: to,
                  decoration: const InputDecoration(labelText: '结束时间（秒）'),
                ),
                if (invalid != null) Text(invalid!),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final x = double.tryParse(from.text), y = double.tryParse(to.text);
                if (x == null || y == null || !x.isFinite || !y.isFinite || x < 0 || y <= x || y - x > 180) {
                  update(() => invalid = '请输入有效的 0–180 秒区间');
                  return;
                }
                Navigator.pop(c, [(x * 1000).round(), (y * 1000).round()]);
              },
              child: const Text('使用此区间'),
            ),
          ],
        ),
      ),
    );
    Future.delayed(const Duration(milliseconds: 400), () {
      from.dispose();
      to.dispose();
    });
    if (range == null || !mounted) return;
    final q = query;
    if (source['id'] == 'lecture-video') {
      q['from_ms'] = range[0];
      q['to_ms'] = range[1];
    } else {
      q['video_ranges'] = {...?q['video_ranges'] as Map?, '${a['objectId']}': range};
    }
    data!['query'] = q;
    await save();
    await refreshContext();
  }

  @override
  void inspectSources() {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('本次实际可用的资料'),
        content: SizedBox(
          width: 650,
          height: 400,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final source in preview?['sources'] as List? ?? []) ...[
                  Text(
                    '${source['label']} · ${source['availability']}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  SelectableText('${source['text'] ?? ''}'),
                  const Divider(),
                ],
              ],
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭'))],
      ),
    );
  }

  @override
  Future<void> pickSources() async {
    final current = (query['objects'] as List? ?? []).cast<String>().toSet();
    final selected = await showDialog<Set<String>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: const Text('仅引用勾选的资料'),
          content: SizedBox(
            width: 420,
            height: 330,
            child: ListView(
              children: [
                for (final card in owner.document!.cards.where(
                  (v) => v.onCanvas && v.id != threadCard.id && owner.document!.visible(v.layer),
                ))
                  CheckboxListTile(
                    title: Text(card.title),
                    subtitle: Text(card.type),
                    value: current.contains(card.id),
                    onChanged: (v) => update(() {
                      v == true ? current.add(card.id) : current.remove(card.id);
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, current), child: const Text('使用这些资料')),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    data!['query'] = {
      'objects': selected.toList(),
      'selection': {},
      'include_video': selected.contains('lecture'),
      'video_ms': owner.widget.playheadMs,
      'object_video_ms': {
        for (final id in selected)
          if (owner.media.localVideoTimes.containsKey(id)) id: owner.media.localVideoTimes[id],
      },
    };
    visuals.clear();
    await save();
    await refreshContext();
  }
}
