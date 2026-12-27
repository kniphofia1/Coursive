import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import 'study_document.dart';
import 'study_citations.dart';

typedef DrawerShortcut = Map<String, dynamic>;

bool _target(StudyDocument doc, StudyCard card) =>
    card.type == 'text' && card.generation.isEmpty && !card.importControl && doc.editable(card.layer);

Map<String, String> get _scopes => {
  'all': l10n.drawerShortcutAll,
  'quote': l10n.drawerShortcutQuote,
  'video': l10n.drawerShortcutVideo,
  'ink': l10n.drawerShortcutInk,
};
Map<String, String> get _modes => {
  'reply': l10n.drawerShortcutReply,
  'transcribe': l10n.inkFairCopy,
  'widget': l10n.drawerDemo,
  'collect': l10n.drawerShortcutCollect,
};

bool validShortcut(DrawerShortcut row) {
  bool short(Object? s, int max) => s is String && s.trim().isNotEmpty && s.runes.length <= max;
  return short(row['label'], 24) &&
      short(row['promptTemplate'], 2000) &&
      _scopes.containsKey(row['scope']) &&
      _modes.containsKey(row['outputMode']) &&
      (row['outputMode'] != 'collect' || short(row['target'], 100));
}

List<DrawerShortcut> defaultShortcuts() => [
  for (final (label, scope, mode, intent) in [
    (l10n.drawerDemo, 'all', 'widget', null),
    (l10n.drawerTranslateIntent, 'quote', 'reply', 'translate'),
    (l10n.drawerParseIntent, 'quote', 'reply', 'parse'),
    (l10n.drawerLogicIntent, 'quote', 'reply', 'logic'),
    (l10n.drawerHintIntent, 'ink', 'reply', 'hint'),
    (l10n.drawerCheckIntent, 'ink', 'reply', 'check'),
    (l10n.drawerSolveIntent, 'ink', 'reply', 'solve'),
    (l10n.inkFairCopy, 'ink', 'transcribe', null),
    (l10n.drawerExplainIntent, 'video', 'reply', 'explain'),
    (l10n.drawerExampleIntent, 'video', 'reply', 'example'),
    (l10n.drawerQuizIntent, 'video', 'reply', 'quiz'),
  ])
    {'label': label, 'scope': scope, 'promptTemplate': label, 'outputMode': mode, 'intent': ?intent},
];

List<DrawerShortcut> restoredShortcuts(List<DrawerShortcut> rows) {
  final defaults = defaultShortcuts();
  return [
    ...defaults,
    for (final row in rows)
      if (!defaults.any((d) => d['label'] == row['label'] && d['promptTemplate'] == row['promptTemplate']))
        row,
  ];
}

Future<List<DrawerShortcut>> readShortcuts(String canvas) async {
  final p = await SharedPreferences.getInstance();
  final list = p.getStringList('canvas.shortcuts.$canvas');
  if (list == null) {
    final defaults = defaultShortcuts();
    await writeShortcuts(canvas, defaults);
    return defaults;
  }
  final result = <DrawerShortcut>[];
  for (final entry in list) {
    try {
      final row = jsonDecode(entry);
      if (row is DrawerShortcut && validShortcut(row)) {
        // Earlier defaults embedded an emoji unsupported by several CJK faces.
        if (row['outputMode'] == 'widget' && row['promptTemplate'] == row['label'] &&
            row['label'] == '✨ ${l10n.drawerDemo}') {
          row['label'] = row['promptTemplate'] = l10n.drawerDemo;
        }
        result.add(row);
      }
    } on FormatException {
      continue;
    }
  }
  return result;
}

Future<bool> writeShortcuts(String canvas, List<DrawerShortcut> rows) async {
  final p = await SharedPreferences.getInstance();
  return p.setStringList('canvas.shortcuts.$canvas', rows.map(jsonEncode).toList());
}

class DrawerShortcutManager extends StatefulWidget {
  const DrawerShortcutManager({super.key, required this.rows, required this.doc});
  final List<DrawerShortcut> rows;
  final StudyDocument doc;
  @override
  State<DrawerShortcutManager> createState() => _ManagerState();
}

class _ManagerState extends State<DrawerShortcutManager> {
  late final rows = List.of(widget.rows);
  Future<void> _edit([int? i]) async {
    final value = await showDialog<DrawerShortcut>(
      context: context,
      builder: (_) => _EditShortcut(doc: widget.doc, initial: i == null ? null : rows[i]),
    );
    if (!mounted || value == null) return;
    setState(() {
      if (i == null) {
        rows.add(value);
      } else {
        rows[i] = value;
      }
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.drawerManageShortcuts),
    content: SizedBox(
      width: 420,
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final (i, row) in rows.indexed)
            ListTile(
              title: Text(row['label']),
              subtitle: Text('${_scopes[row['scope']]} · ${_modes[row['outputMode']]}'),
              onTap: () => _edit(i),
              trailing: IconButton(
                icon: Icon(Icons.delete_outline, size: 18, color: Theme.of(context).colorScheme.error),
                tooltip: l10n.commonDelete,
                onPressed: () => setState(() => rows.removeAt(i)),
              ),
            ),
          ListTile(leading: const Icon(Icons.add, size: 18), title: Text(l10n.drawerNewShortcut), onTap: _edit),
          ListTile(
            leading: const Icon(Icons.restore_rounded, size: 18),
            title: Text(l10n.drawerDefaults),
            onTap: () => setState(() {
              final restored = restoredShortcuts(rows);
              rows..clear()..addAll(restored);
            }),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
      FilledButton(onPressed: () => Navigator.pop(context, rows), child: Text(l10n.commonSave)),
    ],
  );
}

class _EditShortcut extends StatefulWidget {
  const _EditShortcut({required this.doc, this.initial});
  final StudyDocument doc;
  final DrawerShortcut? initial;
  @override
  State<_EditShortcut> createState() => _EditShortcutState();
}

class _EditShortcutState extends State<_EditShortcut> {
  late String label = widget.initial?['label'] ?? '', template = widget.initial?['promptTemplate'] ?? '';
  late String scope = widget.initial?['scope'] ?? 'all', mode = widget.initial?['outputMode'] ?? 'reply';
  late String? target = widget.initial?['target'];
  @override
  Widget build(BuildContext context) {
    final targets = {
      for (final c in widget.doc.cards)
        if (_target(widget.doc, c))
          c.id: c.title.isNotEmpty
              ? c.title
              : c.text.isEmpty
              ? c.id
              : c.text.characters.take(48).toString(),
    };
    final value = <String, dynamic>{
      'label': label.trim(),
      'scope': scope,
      'promptTemplate': template.trim(),
      'outputMode': mode,
      if (mode == 'collect' && targets.containsKey(target)) 'target': target,
    };
    Widget choice(String title, Map<String, String> options, String? current, ValueChanged<String> update) =>
        DropdownButtonFormField<String>(
          decoration: InputDecoration(labelText: title),
          isExpanded: true,
          initialValue: options.containsKey(current) ? current : null,
          items: [
            for (final e in options.entries)
              DropdownMenuItem(
                value: e.key,
                child: Text(e.value, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) {
            if (v != null) setState(() => update(v));
          },
        );
    return AlertDialog(
      title: Text(widget.initial == null ? l10n.drawerNewShortcut : l10n.drawerShortcutEdit),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: Space.sm,
            children: [
              TextFormField(
                initialValue: label,
                decoration: InputDecoration(labelText: l10n.drawerShortcutLabel),
                maxLength: 24,
                onChanged: (v) => setState(() => label = v),
              ),
              choice(l10n.drawerShortcutScope, _scopes, scope, (v) => scope = v),
              TextFormField(
                initialValue: template,
                minLines: 3,
                maxLines: 6,
                maxLength: 2000,
                decoration: InputDecoration(labelText: l10n.drawerShortcutTemplate),
                onChanged: (v) => setState(() => template = v),
              ),
              choice(l10n.drawerShortcutMode, _modes, mode, (v) => mode = v),
              if (mode == 'collect') choice(l10n.drawerShortcutTarget, targets, target, (v) => target = v),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
        FilledButton(
          onPressed: validShortcut(value) ? () => Navigator.pop(context, value) : null,
          child: Text(l10n.commonSave),
        ),
      ],
    );
  }
}

// Append once to the originally selected card. An archived turn can be
// restored or retried without replaying a local edit.
bool collectDrawerAnswer(
  StudyDocument doc,
  String canvas,
  StudyCard? target,
  Map turn,
  Iterable<Map> focus,
  Iterable<Map> snapshots,
) {
  final answer = studyCanvasAnswer('${turn['answer'] ?? ''}').trim();
  if (turn['result']?['recovery_action'] != null ||
      target == null ||
      doc.cardById(target.id) != target ||
      !_target(doc, target) ||
      answer.trim().isEmpty) {
    return false;
  }
  final anchors = <StudyAnchor>[];
  final links = <String>{};
  final sources = studyAnswerSources(
    {
      ...turn,
      'chips': [
        for (final row in focus)
          if (row['object_id'] != null && row['kind'] != 'lesson' && row['kind'] != 'courseware') row,
        for (final snapshot in snapshots) {'kind': 'region', 'anchor': snapshot},
      ],
    },
    doc.cards,
    canvas,
  );
  for (final source in sources) {
    if (source.objectId == target.id || utf8.encode(source.quote).length > 8000) {
      continue;
    }
    final ink = source.kind == 'ink' && source.strokeIds.isNotEmpty;
    final id = ink ? source.strokeIds.first : source.objectId;
    final card = doc.cardById(id);
    if (ink) {
      final stroke = doc.strokeById(id);
      if (stroke == null || !doc.visible(stroke.layer)) continue;
    } else if (card == null || !doc.visible(card.layer)) {
      continue;
    }
    final kind = ink
        ? 'ink'
        : switch (card?.type) {
            'pdfdoc' || 'pdf' => 'pdf',
            'lecture' || 'video' => 'video',
            'image' => 'image',
            _ => 'text',
          };
    final a = StudyAnchor.fromJson({
      ...source.json(),
      'kind': kind,
      if (source.id.isEmpty || source.id == 'null') 'id': studyId(),
      if (kind == 'pdf' && source.page == 0 && card != null) 'page': card.page,
    });
    final params = {
      if (ink) 'ink': '1',
      if (a.page > 0) 'page': '${a.page}',
      if (kind == 'video') 't': '${a.timeStartMs ~/ 1000}',
    };
    links.add(
      Uri(
        scheme: 'coursive',
        host: 'canvas',
        pathSegments: [canvas, id],
        queryParameters: params.isEmpty ? null : params,
      ).toString(),
    );
    anchors.add(a);
  }
  if (links.isEmpty || target.sources.length + anchors.length > 2002) {
    return false;
  }
  final text = [
    if (target.text.isNotEmpty) target.text,
    answer.trim(),
    [for (final (index, uri) in links.indexed) '[${l10n.drawerShortcutSource} ${index + 1}](<$uri>)'].join(' · '),
  ].join('\n\n');
  if (utf8.encode(text).length > 800000) return false;
  doc.checkpoint();
  target.text = text;
  target.format = 'markdown';
  target.sources = [...target.sources, ...anchors];
  doc.changed();
  return true;
}
