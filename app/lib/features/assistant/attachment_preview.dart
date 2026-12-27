import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/space.dart' as domain;
import '../../l10n/l10n.dart';
import '../courseware/courseware_reader.dart';
import '../library/canvas_folder_browser.dart';
import '../study_canvas/study_image_reader.dart';
import '../study_canvas/study_paper_reader.dart';
import '../../widgets/states.dart';

typedef PlaceCards = void Function(List objects);

class AttachmentPreview extends StatefulWidget {
  const AttachmentPreview({
    super.key,
    required this.api,
    required this.file,
    this.space,
    this.canvas,
    this.place,
    this.contains,
    this.preferredAction,
  });
  final Api api;
  final Map file;
  final bool? preferredAction;
  final String? space, canvas;
  final PlaceCards? place;
  final bool Function(String)? contains;
  @override
  State<AttachmentPreview> createState() => _PreviewState();
}

class _PreviewState extends State<AttachmentPreview> {
  Api get api => widget.api;
  Map get file => widget.file;
  int page = 1, count = 1;
  bool busy = false, loading = true, missing = false, placed = false;
  Map? material;
  Uint8List? image;
  String? text;
  String get ext => file['name'].toString().split('.').last.toLowerCase();

  @override
  void initState() {
    super.initState();
    if (file['source'] == 'library') material = file;
    load(1);
  }

  Future<Map> render(int n) async =>
      await api.post('/api/attachments/preview', {'ref': file, 'page': n})
          as Map;
  Future<void> load(int n) async {
    if (n < 1 || n > count) return;
    setState(() {
      loading = true;
      missing = false;
    });
    try {
      if (ext == 'pdf') {
        final result = await render(n);
        image = base64Decode(result['image']);
        text = result['page']['text'];
        count = result['page']['count'];
        page = n;
      } else if (['jpg', 'jpeg', 'gif', 'png', 'webp'].contains(ext)) {
        image = await api.attachmentBytes(file);
      } else if ([
        'txt',
        'md',
        'markdown',
        'srt',
        'vtt',
        'csv',
        'json',
      ].contains(ext)) {
        text = utf8.decode(await api.attachmentBytes(file));
      }
    } catch (_) {
      missing = true;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<String> read(int n) async =>
      n == page ? text ?? '' : (await render(n))['page']['text'] as String;
  Future<Map> search(String query, int first) async {
    final items = <Map>[];
    if (query.isEmpty) return {'items': items};
    for (int i = first; i <= count && mounted; i++) {
      final value = await read(i);
      final hit = value.toLowerCase().indexOf(query.toLowerCase());
      if (hit >= 0) {
        items.add({
          'page': i,
          'title': value.substring(
            (hit - 24).clamp(0, value.length),
            (hit + 56).clamp(0, value.length),
          ),
        });
      }
      if (items.length >= 20) return {'items': items, 'next': i + 1};
    }
    return {'items': items};
  }

  Widget reader() {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (missing) {
      return Center(
        child: TextButton(
          onPressed: () => load(page),
          child: Text('${l10n.attMissing} ${l10n.commonRetry}'),
        ),
      );
    }
    if (image == null) {
      return text == null
          ? Center(child: Text(l10n.attUnsupported))
          : CoursewarePreview(text!);
    }
    final body = studyImageViewport(
      key: ValueKey(page),
      child: Center(child: Image.memory(image!, fit: BoxFit.contain)),
    );
    if (ext != 'pdf') return body;
    return Column(
      children: [
        Expanded(
          child: StudyPaperReader(
            body: body,
            page: page,
            count: count,
            navigation: search,
            read: read,
            jump: load,
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: l10n.attPrev,
              icon: const Icon(Icons.chevron_left),
              onPressed: page > 1 ? () => load(page - 1) : null,
            ),
            Text('$page / $count'),
            IconButton(
              tooltip: l10n.attNext,
              icon: const Icon(Icons.chevron_right),
              onPressed: page < count ? () => load(page + 1) : null,
            ),
          ],
        ),
      ],
    );
  }

  String get cardId => 'attachment-${file['sha256'] ?? file['materialId']}-0';
  bool get onCanvas => widget.contains?.call(cardId) == true;
  Future<void> action(bool library) async {
    setState(() => busy = true);
    try {
      if (library && material != null) {
        await showDialog<void>(
          context: context,
          builder: (_) => Dialog(
            child: CanvasFolderBrowser(
              api: api,
              canvas: material!['owner'],
              libraryRoot: null,
              initialQuery: material!['name'],
            ),
          ),
        );
      } else if (library) {
        var space = widget.space ?? await api.spaceIdFor();
        if (widget.canvas != null) {
          final spaces = await api.spaces();
          space =
              spaces
                  .where((s) => s.canvases.contains(widget.canvas))
                  .firstOrNull
                  ?.id ??
              space;
        }
        material = await api.post('/api/attachments/save', {
          'ref': file,
          'target': space,
        }) as Map;
      } else {
        if (onCanvas && widget.place != null) {
          widget.place!([
            {'id': cardId},
          ]);
          Navigator.pop(context);
          return;
        }
        String? target = widget.canvas;
        if (target == null) {
          final all = await api.listCanvases() as List;
          if (!mounted) return;
          target = await showDialog<String>(
            context: context,
            builder: (c) => SimpleDialog(
              title: Text(l10n.attSelect),
              children: [
                ListTile(
                  leading: const Icon(Icons.add),
                  title: Text(l10n.courseNewCanvas),
                  onTap: () => Navigator.pop(c, ''),
                ),
                for (final row in all)
                  ListTile(
                    title: Text(row['title']),
                    onTap: () => Navigator.pop(c, row['id']),
                  ),
              ],
            ),
          );
          if (target == null) return;
          if (target.isEmpty) {
            target = (await api.createCanvas(title: file['name']))['id'];
          }
        }
        final result = await api.post('/api/attachments/place', {
          'ref': file,
          'target': target,
          'editing': widget.place != null,
        }) as Map;
        if (!mounted) return;
        widget.place?.call(result['objects'] as List);
        placed = true;
        if (widget.place != null) Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = Scaffold(
      appBar: AppBar(leading: const CloseButton(), title: Text(file['name'])),
      body: reader(),
      bottomNavigationBar: SafeArea(
        child: Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton(
              autofocus: widget.preferredAction == true,
              onPressed: busy ? null : () => action(true),
              child: Text(material == null ? l10n.attSave : l10n.attView),
            ),
            TextButton(
              autofocus: widget.preferredAction == false,
              onPressed: busy ? null : () => action(false),
              child: Text(
                placed
                    ? l10n.attPlaced
                    : widget.canvas == null
                    ? l10n.attSelect
                    : onCanvas
                    ? l10n.attLocate
                    : l10n.attPlace,
              ),
            ),
          ],
        ),
      ),
    );
    return MediaQuery.sizeOf(context).width < 1100
        ? Dialog.fullscreen(child: body)
        : Dialog(
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000, maxHeight: 840),
              child: body,
            ),
          );
  }
}

class AttachmentChips extends StatelessWidget {
  const AttachmentChips(
    this.api,
    this.files, {
    super.key,
    this.space,
    this.canvas,
    this.place,
    this.contains,
    this.remove,
  });
  final Api api;
  final List files;
  final String? space, canvas;
  final PlaceCards? place;
  final bool Function(String)? contains;
  final Future<bool> Function(Map)? remove;

  Future<void> detach(BuildContext context, Map f) async {
    final toast = Toast.of(context);
    try {
      if (!await remove!(f)) return;
    } catch (_) {
      toast.show(ToastMessage(l10n.attDetachError, kind: ToastKind.error));
      return;
    }
    // The stored reference must disappear before requesting collection.
    // Library references never confer permission to delete an original.
    if (f['source'] == 'library') return;
    final id = f['sha256'];
    if (id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) return;
    final owner = f['source'] == 'canvas' ? canvas : null;
    if (f['source'] == 'canvas' && owner == null) return;
    final query = owner == null
        ? ''
        : '?canvas=${Uri.encodeQueryComponent(owner)}';
    try {
      await api.delete('/api/attachments/$id$query');
    } catch (error) {
      if (error is ApiError && (error.status == 409 || error.status == 404)) {
        return;
      }
      toast.show(ToastMessage(l10n.attReleaseError, kind: ToastKind.error));
    }
  }

  Future<void> open(BuildContext context, Map f, [bool? action]) =>
      showDialog<void>(
        context: context,
        builder: (_) => AttachmentPreview(
          api: api,
          file: f,
          space: space,
          canvas: canvas,
          place: place,
          contains: contains,
          preferredAction: action,
        ),
      );
  Future<void> menu(BuildContext context, Map f) async {
    final located =
        contains?.call("attachment-${f['sha256'] ?? f['materialId']}-0") ==
        true;
    final choice = await showModalBottomSheet<bool>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(
                f['source'] == 'library' ? l10n.attView : l10n.attSave,
              ),
              onTap: () => Navigator.pop(c, true),
            ),
            ListTile(
              leading: const Icon(Icons.dashboard_outlined),
              title: Text(
                canvas == null
                    ? l10n.attSelect
                    : located
                    ? l10n.attLocate
                    : l10n.attPlace,
              ),
              onTap: () => Navigator.pop(c, false),
            ),
          ],
        ),
      ),
    );
    if (choice != null && context.mounted) await open(context, f, choice);
  }

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 4,
    children: [
      for (final f in files.whereType<Map>())
        GestureDetector(
          onLongPress: () => menu(context, f),
          onSecondaryTap: () => menu(context, f),
          child: InputChip(
            avatar: const Icon(Icons.attach_file, size: 16),
            label: Text(
              '${f["name"]}${f["localOnly"] == true ? " · ${l10n.attLocal}" : ""}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: () => open(context, f),
            onDeleted: remove == null ? null : () => detach(context, f),
          ),
        ),
    ],
  );
}
