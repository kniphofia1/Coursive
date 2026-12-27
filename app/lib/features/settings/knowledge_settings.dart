import '../../core/api.dart' show errorText;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../core/daemon_service.dart';
import '../../core/open_path.dart';
import '../../theme/tokens.dart';
import '../../widgets/pickers.dart';
import '../../widgets/states.dart';
import 'notion_page.dart';
import 'obsidian_settings.dart';
import 'settings_common.dart';
import '../../l10n/l10n.dart';

/// The 知识库 pane: where the library lives, and where it goes.
class KnowledgeSettings extends StatefulWidget {
  const KnowledgeSettings({super.key, required this.settings});
  final ServerSettings settings;
  @override
  State<KnowledgeSettings> createState() => _KnowledgeSettingsState();
}

class _KnowledgeSettingsState extends State<KnowledgeSettings> {
  final _courseTpl = TextEditingController();
  final _lectureTpl = TextEditingController();
  Map<String, dynamic> _notion = const {};
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _fill();
    widget.settings.addListener(_fill);
    _loadNotion();
    _sub = context.read<AppState>().events.listen((e) {
      if ('${e['type']}'.startsWith('notion_') && e['type'] != 'notion_progress') _loadNotion();
    });
  }

  @override
  void dispose() {
    widget.settings.removeListener(_fill);
    _sub?.cancel();
    _courseTpl.dispose();
    _lectureTpl.dispose();
    super.dispose();
  }

  /// Takes the saved templates once they arrive, without clobbering typing.
  void _fill() {
    final tpl = widget.settings.values['library.templates'];
    if (_courseTpl.text.isEmpty) _courseTpl.text = tpl is Map ? '${tpl['course'] ?? '{title}'}' : '{title}';
    if (_lectureTpl.text.isEmpty) _lectureTpl.text = tpl is Map ? '${tpl['lecture'] ?? '{date} {title}'}' : '{date} {title}';
  }

  Future<void> _loadNotion() async {
    if (!mounted) return;
    try {
      final r = await context.read<AppState>().api.get('/api/notion') as Map;
      if (mounted) setState(() => _notion = r.cast<String, dynamic>());
    } catch (_) {
      // The detail page performs its own read and reports connection failures.
    }
  }

  void _open(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page)).then((_) => _loadNotion());

  @override
  Widget build(BuildContext context) {
    final daemon = context.watch<DaemonService>();
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final v = widget.settings.values;
    final vault = '${v['obsidian.vault'] ?? ''}';
    final notionOn = _notion['connected'] == true;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SettingsGroup(title: l10n.knowledgeConnectApps, padding: const EdgeInsets.symmetric(vertical: Space.sm), children: [
        _IntegrationTile(
          mark: const BrandMark('assets/brands/obsidian.svg'),
          title: 'Obsidian',
          subtitle: vault.isEmpty ? l10n.knowledgeObsidianSubtitle : '${p.basename(vault)} / ${v['obsidian.folder'] ?? ''}${v['obsidian.auto'] == true ? l10n.knowledgeAutoExportSuffix : ''}',
          on: vault.isNotEmpty,
          onTap: () => _open(ObsidianPage(settings: widget.settings)),
        ),
        _IntegrationTile(
          mark: const BrandMark(notionLogo, mono: true),
          title: 'Notion',
          subtitle: notionSummary(_notion),
          on: notionOn,
          error: notionOn && '${(_notion['last'] as Map?)?['error'] ?? ''}'.isNotEmpty,
          onTap: () => _open(const NotionPage()),
        ),
      ]),
      _ScopeGroup(settings: widget.settings),
      SettingsGroup(title: l10n.commonLibrary, children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.commonLocation),
          subtitle: Text(daemon.libraryRoot),
          trailing: canOpenFolders ? IconButton(tooltip: l10n.commonOpen, onPressed: () => openPath(daemon.libraryRoot), icon: const Icon(Icons.open_in_new_rounded)) : null,
        ),
        const SizedBox(height: Space.sm),
        Text(l10n.knowledgeFolderTemplates, style: tt.titleSmall),
        const SizedBox(height: Space.xs),
        Text(l10n.knowledgeFolderTemplatesHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        const SizedBox(height: Space.md),
        Row(children: [
          Expanded(child: TextField(controller: _courseTpl, decoration: InputDecoration(labelText: l10n.knowledgeCourseFolder, isDense: true))),
          const SizedBox(width: Space.md),
          Expanded(child: TextField(controller: _lectureTpl, decoration: InputDecoration(labelText: l10n.knowledgeLectureFolder, isDense: true))),
          const SizedBox(width: Space.sm),
          FilledButton.tonal(
            onPressed: () async {
              try {
                await widget.settings.put('library.templates', {'course': _courseTpl.text.trim(), 'lecture': _lectureTpl.text.trim()});
                if (context.mounted) showToast(context, l10n.knowledgeTemplatesSaved, kind: ToastKind.success);
              } catch (e) {
                if (context.mounted) showToast(context, l10n.commonSaveFailed(errorText(e)), kind: ToastKind.error);
              }
            },
            child: Text(l10n.commonSave),
          ),
        ]),
        const SizedBox(height: Space.md),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.ios_share_rounded),
          title: Text(l10n.knowledgeSkillExport),
          subtitle: Text(l10n.knowledgeSkillExportHint),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _export(context),
        ),
      ]),
    ]);
  }

  Future<void> _export(BuildContext context) async {
    final ctl = TextEditingController();
    final root = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.knowledgeSkillExportAction),
        content: SizedBox(
          width: 440,
          child: FolderField(
            controller: ctl,
            autofocus: true,
            label: l10n.knowledgeTargetFolder,
            helper: l10n.knowledgeTargetFolderHelper,
            onSubmitted: (v) => Navigator.pop(context, v.trim()),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(context, ctl.text.trim()), child: Text(l10n.commonExport)),
        ],
      ),
    );
    if (root == null || root.isEmpty || !context.mounted) return;
    try {
      final r = await context.read<AppState>().api.post('/api/library/export', {'root': root}) as Map;
      if (context.mounted) showToast(context, l10n.knowledgeExported(r['exported']), kind: ToastKind.success);
    } catch (e) {
      if (context.mounted) showToast(context, l10n.commonExportFailed(errorText(e)), kind: ToastKind.error);
    }
  }
}

class _IntegrationTile extends StatelessWidget {
  const _IntegrationTile({required this.mark, required this.title, required this.subtitle, required this.on, required this.onTap, this.error = false});
  final Widget mark;
  final String title, subtitle;
  final bool on, error;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: Space.xs),
      leading: mark,
      title: Text(title),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: error ? TextStyle(color: cs.error) : null),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (on)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xxs),
            decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(Corners.full)),
            child: Text(l10n.commonConnected, style: tt.labelSmall?.copyWith(color: cs.onSecondaryContainer)),
          ),
        const SizedBox(width: Space.xs),
        const Icon(Icons.chevron_right_rounded),
      ]),
      onTap: onTap,
    );
  }
}

/// What the Obsidian export and the Notion sync carry (setting
/// `knowledge.scope`): every course or chosen ones, with or without
/// transcripts.
class _ScopeGroup extends StatelessWidget {
  const _ScopeGroup({required this.settings});
  final ServerSettings settings;

  Map<String, dynamic> get _scope {
    final v = settings.values['knowledge.scope'];
    return v is Map ? v.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<void> _put(BuildContext context, Map<String, dynamic> scope) async {
    try {
      await settings.put('knowledge.scope', scope);
    } catch (e) {
      if (context.mounted) showToast(context, l10n.commonSaveFailed(errorText(e)), kind: ToastKind.error);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: settings, builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final scope = _scope;
    final chosen = [for (final id in (scope['courses'] as List?) ?? const []) '$id'];
    final transcripts = scope['skip_transcripts'] != true;
    return SettingsGroup(title: l10n.knowledgeScopeTitle, children: [
      ListTile(
        key: const ValueKey('knowledge-scope-courses'),
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.school_outlined),
        title: Text(l10n.commonCourses),
        subtitle: Text(chosen.isEmpty ? l10n.knowledgeScopeAll : l10n.knowledgeScopeSome(chosen.length)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () async {
          final courses = context.read<AppState>().courses;
          final picked = await showDialog<List<String>>(
            context: context,
            builder: (_) => _CoursePicker(courses: courses, chosen: chosen),
          );
          if (picked != null && context.mounted) await _put(context, {...scope, 'courses': picked});
        },
      ),
      SwitchListTile(
        key: const ValueKey('knowledge-scope-transcripts'),
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(Icons.subtitles_outlined),
        title: Text(l10n.knowledgeScopeTranscripts),
        subtitle: Text(l10n.knowledgeScopeTranscriptsHint),
        value: transcripts,
        onChanged: (on) => _put(context, {...scope, 'skip_transcripts': !on}),
      ),
      const SizedBox(height: Space.xs),
      Text(l10n.knowledgeScopeFooter, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
    ]);
  }
}

/// Every course, which also takes courses added later, or a chosen set.
class _CoursePicker extends StatefulWidget {
  const _CoursePicker({required this.courses, required this.chosen});
  final List<Course> courses;
  final List<String> chosen;

  @override
  State<_CoursePicker> createState() => _CoursePickerState();
}

class _CoursePickerState extends State<_CoursePicker> {
  late bool _all = widget.chosen.isEmpty;
  // Courses no longer in the library drop out of the selection.
  late final Set<String> _ids = {
    for (final c in widget.courses)
      if (widget.chosen.contains(c.id)) c.id,
  };

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final empty = !_all && _ids.isEmpty;
    return AlertDialog(
      title: Text(l10n.knowledgeScopePickTitle),
      contentPadding: const EdgeInsets.fromLTRB(Space.xl, Space.lg, Space.xl, 0),
      content: SizedBox(
        width: 440,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SegmentedButton<bool>(
            segments: [
              ButtonSegment(value: true, label: Text(l10n.knowledgeScopeAll)),
              ButtonSegment(value: false, label: Text(l10n.knowledgeScopeChosen)),
            ],
            selected: {_all},
            showSelectedIcon: false,
            onSelectionChanged: (v) => setState(() => _all = v.first),
          ),
          const SizedBox(height: Space.sm),
          Text(
            _all ? l10n.knowledgeScopeAllHint : (empty ? l10n.knowledgeScopeNone : l10n.knowledgeScopeSome(_ids.length)),
            style: tt.bodySmall?.copyWith(color: empty ? cs.error : cs.onSurfaceVariant),
          ),
          const SizedBox(height: Space.sm),
          if (!_all)
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final c in widget.courses)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _ids.contains(c.id),
                    title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: c.teacher.isEmpty && c.term.isEmpty
                        ? null
                        : Text([c.teacher, c.term].where((s) => s.isNotEmpty).join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis),
                    onChanged: (on) => setState(() => on == true ? _ids.add(c.id) : _ids.remove(c.id)),
                  ),
              ]),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
        FilledButton(
          onPressed: empty ? null : () => Navigator.pop(context, _all ? <String>[] : [for (final c in widget.courses) if (_ids.contains(c.id)) c.id]),
          child: Text(l10n.commonSave),
        ),
      ],
    );
  }
}
